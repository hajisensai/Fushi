//! 缓存层（设计 §2.2 的 `notes` / `cards`、§2.3 的统计列、§2.5 的「物化笔记 / 卡片缓存（逐卡重放）」）：出卡、浏览、
//! 统计读的三张表。全部是「索引（`derive.rs` / `weigh.rs`）+ 宿主给的缓存配置」的纯函数：[Index::rebuild_all] 最后
//! 整份物化，[Index::settle] 收尾时只重算这一批碰到的笔记 / 卡，两条路出来的行逐行相同（测试与 `parity.rs` 钉死）。
//!
//! **行值只有一份实现**：从索引拼出协议 3 那批纯函数要的输入——实体的身份记录、活着的修改行（`derive.rs`
//! [Index::edit_lines_as]，冻结判定同一份拼法）、标签（[Index::tags_of]）、日志的投影行 JSON（`store/sync2` 的
//! `log_json`）——再调同一批函数：笔记视图 / 笔记类型视图 / 卡片血统与标志（`crate::registers`）、笔记行与卡行的
//! 列（`store/caches.rs` 的 `note_row` / `card_row` / `Material`）、重放（`crate::sync2::replay`，链尾与归属组的
//! 选取规则 `tails_with` / `group_lineage`）、卡片状态与有效复习投影（`crate::history`）、统计归属与 Anki 副本去重
//! （`caches.rs` 的 `stat_groups` / `anki_duplicate_log_ids`）。这里只有「从哪读、按什么粒度重算、往哪写」。
//!
//! # 表
//!
//! - `notes(col, id, …)`：列与协议 3 的 `srs_notes_cache` 相同（去掉 `profile_uid`）。ID 列存 [Ref]（规范 UUID 16 字节，
//!   其余文本）。
//! - `cards(col, id, …)`：列与 `srs_cards_cache` 相同。行只给「存在的笔记应有的卡」（笔记 × 模板 / cloze 序号）。
//!   出卡（`cmd/study.rs`）的五个部分索引 `cards_new_position` / `cards_new_freq` / `cards_learning` /
//!   `cards_review_due` / `cards_tally` 与协议 3 v9 的 `idx_srs_cards_cache_*` 逐列相同（`profile_uid` 换成 `col`）；
//!   自定义学习「只复习这一作」走 `notes_source`（协议 3 v25 `idx_srs_notes_cache_source`）。
//! - `anki_members(col, kind, num, canon, note)`：AnkiConnect 数字 id 的成员反查（`cmd/columns.rs` 按号查不到规范 ID
//!   的号时走它；G7-4g）。`kind` = [EntKind::Note] / [EntKind::Card]，`num` = 成员 ID 的号（`anki_numeric_id`），
//!   `canon` = 它归到的规范笔记 / 卡（有 `notes` / `cards` 行的那个），`note` = 所属的规范笔记（随笔记的行一起删、
//!   一起重写，[Index::member_numbers]）。笔记的成员 = 别名类里出现过的成员；卡的成员 = 别名类里出现过的成员，
//!   **加上从没在操作里出现过的带盐卡**：笔记的成员 × 模板的成员按卡的公式（`gen4_ids::rules::card`）算出来的 ID
//!   ——协议 3 给从没复习、没改过的卡也发了号（缓存行的 `anki_id`），新代的别名表里没有那个带盐 ID（它只记操作里
//!   出现过的 ID），号从这里来。内置笔记类型的模板从不作为实体出现（只嵌在宿主配置里），它的成员由笔记类型的成员
//!   按规则算（`class.rs` `builtin_template_members`）。每一边都取规范 ID 自己加出现过的成员：随机 ID 的笔记（规范 ID 就是它协议 3 的 ID）配
//!   带盐的模板、带盐的笔记配内置模板时规范 ID 那一边就是旧号的来源，类里另有成员（随机 ID 笔记的旧并入兜底副本，
//!   `gen4_ids::alias` 的 `root_fallbacks`）时也不能丢；规范 ID 是新代才有的那种（带盐的类）多出来的组合没有旧号，
//!   不撞别人的号就无害（与多盐交叉组合是同一类取舍；规范卡自己那个组合不写，它的号在 `cards.anki_id`）。
//!   **量级（第五波定，不收窄到同盐组合）**：一张卡的行数 = (1 + 笔记成员数) × (1 + 模板成员数)。内置模板的成员
//!   由笔记类型的成员按盐各算一个，所以 k 个盐（并入过 k 个 profile 的内置笔记类型）下每张内置笔记的卡是
//!   (k+1)² 行，只配同盐是 k+1 行（加规范自己）；k 实际是 1～2（一个 profile 并入过另一个才是 2），即每卡 4～9 行
//!   对 2～3 行，库按卡线性，不随别的量放大。收窄要在这里认出笔记成员的盐（逐盐 `rules::note(盐, guid)` 对比），
//!   换来的只是少几行无旧号的组合，没收益，不做；交叉组合的号是新 UUID 的号，与真实卡撞号的概率同随机 53 位号。
//!   行是「别名表 + 应有的卡」的函数，所以落在缓存层、随笔记的行维护（别名表变了的行经 [Index::moved_rows] 牵动
//!   所属笔记重算），重建同样物化。
//!   **为什么不在迁移时把协议 3 `srs_cards_cache` 的卡 ID 写进别名表**：别名表是「操作集合 + 盐 + 内置表」的函数
//!   （`alias.rs` 文件头「证据」），`rebuild_all` 会把迁移另写的行清掉；要写进真相只能给每张没出现过的卡造一条身份
//!   记录操作（真相多出与卡数同阶的操作，语义摘要与对拍都跟着变）。这里由同一份真相算出同一批号：迁移出来的库上
//!   协议 3 每张卡的号都查得到（`migrate_tests.rs` `every_protocol_3_card_number_resolves_after_migration`），且可重建。
//! - `stats(col, at, log, card, …)`：有效复习投影（协议 3 的 `srs_stat_reviews`，列 = `history::StatRow`）。`card` 是
//!   **归属卡**（`caches::stat_groups`：日志所属的卡可见就是它，否则是继承它历史的可见卡，归属随血统与可见性变），
//!   按发生时刻聚簇——统计读侧（#3287）那条「全部投影行按时刻
//!   升序」的查询是一次顺序扫、不解码任何操作体。
//!
//! # 取舍（G6c-3 定）
//!
//! - **`updated_at`**：协议 3 是写缓存行那一刻的本机时钟，不是真相的函数（重建一次就变）。这里取「这条笔记活着的
//!   写入里最大的 HLC 物理时刻」：身份记录、没被支配 / 清除 / 扣住的修改（带旧戳的取旧戳的 HLC）、没被清除的标签
//!   操作。语义是「这条笔记的内容最后一次被改的时刻」，换代后读它的浏览排序看到的是内容时间而不是本机刷新时间。
//!   对拍不比这一列。
//! - **`server_time`**：协议 3 里日志与修改的 S(e) 是本机收到它的时刻（迁移来的旧数据是旧戳里那份）；它只当排序键里
//!   给超前 HLC 钳位用。新代只有承袭来的那份（`HeritageStamp.server_time` / `Log4.server_time`），原生操作没有——
//!   没有就不钳位。协议 3 的钳位依赖本机收到的时刻，是本机状态，不搬。
//! - **统计列单独一张表，不并进 `log_ix`**：`log_ix` 是索引层，一条日志操作一行、按日志所属卡排；统计行是重放的输出，
//!   一个规范日志 ID 一行、按归属卡算，归属随血统与可见性变。并进 `log_ix` 会让索引层的逐条维护依赖缓存层的计算，
//!   而且读侧还得另建按时刻的索引。体积代价：每行约 col 1 + at 6 + log 17 + card 17 + 6 个小整数 ≈ 55 B，加按归属卡
//!   的索引约 40 B；样本库的 33 万条有效复习约 30 MB（以样本探针 `gen4_sample_index` 的实测为准）。
//! - **缓存配置**：本机状态表 `derive_cfg` 的 `"caches"` 项（值 = `caches::CacheConfig::parse` 吃的 JSON）。没设 =
//!   不物化（三张表这个集合没有行）：配置只有宿主知道，接线（G7）在第一次重建前写进去；配置变了调
//!   [Index::rebuild_caches]（只重建这一层）。解析结果（归一 + `CacheConfig::parse`，几百 KB 的内置模板文本逐个字段引用
//!   查别名表，实测毫秒级）由库句柄跨命令记住（[CfgMemo]），每次用之前按「原文 + 原文里每个 ID 此刻的规范形」核对。
//!
//! # 别名：**缓存层按规范 ID 物化**（设计 §5.3「别名层接线」，G9-2）
//!
//! 三张表的 ID 列（笔记、笔记类型、牌组、卡、模板、最后一条日志、统计行的卡与日志）都是规范 ID（别名表 `alias.rs`
//! [Index::canonical]）；协议 3 的缓存表是原值 ID，对拍时先把协议 3 一侧改写成规范 ID（`compare.rs` 文件头「按规范
//! ID 比」）。各处：
//!
//! 1. **应有的卡**按规则算：规范笔记 + 规范模板派生规范卡（`gen4_ids::rules::card`，与 `registers::card_id` 同一个公
//!    式），从没出现在操作里的卡也给得出，第一次复习之后不换 ID。宿主给的配置里的内置定义 ID 先归一
//!    （[Index::canonical_config]：查表，表里没有的按内置规则表 `builtin_rule_canon`）。
//! 2. **一个寄存器的写入按整个别名类归并**：活着的写入取 [Index::class_lines]（`class.rs`），类里多个成员、或有归回
//!    的写入者时按类重判；只有一个成员、没有归回写入者的走 `reg_ix` 的现成状态。
//! 3. 修改行 / 日志投影行 JSON 里的 ID 归一（[Index::canonical_json]）；一条规范日志在类里有多份时取最小的那条操作。
//! 4. 标签：成员的 `tag_ix` 行并起来判（[Index::class_tags]）。
//! 5. 别名表变了：`alias.rs` 记下变了规范 ID 的 ID（连同前后的规范 ID，`alias_moves`）与归回写入者变没变
//!    （`writers_moved`）。收尾时逐个 ID 按键找引用它的行（[Index::moved_rows]），已不是规范 ID 的行删掉、按新规范 ID
//!    重算；写入者归回变了或变动的 ID 多于 [MOVES_IN_PLACE] 时整层重建。别名表还没重算（[Index::hold_aliases]）时缓存
//!    不动，攒到重算之后的那次收尾。
//!
//! # 变更记录（`cache_gen` / `cache_log`，G7-4d）
//!
//! 常驻的读者（浏览会话 `cmd/browse.rs`）要知道「上次读过之后缓存行变了哪些」。协议 3 靠写连接上的临时触发器记 id；
//! 这里由刷新自己记：每次收尾里行可能变了的笔记（重算 / 删掉的笔记、写了卡行的卡所属的笔记、别名挪走时被删的旧 ID
//! 与引用它的行的原值笔记 ID）记成一个新的**代号**（`cache_gen.gen` + 1，`cache_log` 每条笔记一行）；整层重建（
//! [Index::materialize_caches] 的三条路）把代号 + 1 并把**下限** `floor` 抬到它、清空记录——代号低于下限的读者只能
//! 整份重读。记录超过 [LOG_KEEP] 行时从代号旧的一头删到剩一半、下限抬到删掉的最大代号（只有比它还旧的读者整份
//! 重读；`logged` = 记录现有行数）。读者一次要重读多少才改成整份重读由读者自己判。两张表是本机状态（不在 `DERIVED_TABLES`、不参与对拍），
//! 与缓存行在同一个事务里写，回滚一起回滚。
//!
//! 没并起来的：清除、不可信仍按原值实体判（`class.rs` 文件头「没有并起来的」）；扣住按类判（G7-4g，`weigh.rs` 文件头
//! 「扣住的删除」），状态记在原值写入上，这里按类拼行时原样拿来。

//! # 与协议 3 的差别（都是「协议 3 依赖到达顺序 / 本机状态」）
//!
//! - `updated_at`、`server_time` 见上。
//! - 不成形的身份记录：笔记身份记录 / 修改算不出视图（缺 `noteTypeId`、字段类型不对）或笔记 ID 不是 UUID（卡 ID 由它
//!   派生）时这条笔记没有行（也没有卡行），
//!   笔记类型算不出时当作不在；协议 3 的 `caches::rebuild` / `refresh` 在这里整次失败。对拍在协议 3 这样失败时不比
//!   缓存三类（`parity.rs` [cache_pairs] 的口径）。
//! - 同一个旧修改记录 ID 下的两条不同修改（复制出来的两份旧库各自以同一个写入者续写了同一个 seq）：新代是两条独立的
//!   操作，都进视图；协议 3 的投影表按修改记录 ID 只存一行，留哪条看先收到哪份。
//! - 推迟的收尾：协议 3 收段会话里推迟的重放（`sync2_replay_pending`）没跑之前，缓存读到的是旧的重放结果；没刷新过的
//!   旧合成标签行（`sync2:tags:<笔记>`）可能与标签 OR-Set 不一致。新代没有推迟的重放，标签直接取 OR-Set。
//! - 重放写回：协议 3 只重放这一批碰到的卡的归属组，结果写回日志行、留到下次被碰到；一条日志落在两个链尾的归属组里
//!   （一张卡被两张后继卡继承）时，留下的是最后一次重放它的那组的结果。这里每次都对整个连通分量按链尾 ID 升序重放，
//!   后一组的结果为准（与协议 3 一次刷新里的顺序相同）。
//!
//! # 粒度
//!
//! 卡的状态取决于它的血统、血统上的日志，而日志的结果取决于它所在归属组的链尾——也就是整个「前身 ↔ 后继」连通分量
//! （链接按 `historyFrom/` 键、不看值，与协议 3 的 `Links` 同口径）。所以重算的单位是连通分量：一批碰到的笔记的卡、碰到
//! 的卡，扩成它们的连通分量，再按「有同一 Anki 复习时刻日志」扩到不动点（统计去重要看全，与协议 3 同）。

use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet, VecDeque};
use std::sync::Arc;
use std::thread::ScopedJoinHandle;

use rusqlite::types::ValueRef;
use rusqlite::{OptionalExtension, params};
use serde_json::{Map, Value, json};

use super::alias::key_ids_by;
use super::class::{IdText, builtin_template_members, json_ids_by};
use super::derive::{Index, R_LIVE, Ref, Reg, Settled, body_of};
use super::schema::sql;
use super::truth::LogRead;
use crate::anki_import_rules::derived_log_hlc;
use crate::gen4::heritage::SlotBody;
use crate::gen4::name::{read_edit_key, write_edit_key};
use crate::gen4::op::{Body4, Log4};
use crate::gen4::stamp::StampHlc;
use crate::gen4_ids::alias::strict_id;
use crate::gen4_ids::rules;
use crate::history::{self, StoredLog};
use crate::registers::{self, StoredEdit};
use crate::store::caches::{
    self, AnkiStatKey, CARD_FLAG_KEYS, CacheConfig, CacheSignature, CardFlags, Material, NoteInfo,
    TypeInfo, add_descendants, anki_duplicate_log_ids, card_row, note_row, sorted_ids, stat_groups,
};
use crate::store::projections::LogsByCard;
use crate::store::schema::anki_numeric_id;
use crate::store::sync2::{
    canonical, config, group_lineage, log_json, note_type_key_affects_caches, tails_with,
};
use crate::sync2::codec::{Reader, Writer};
use crate::sync2::hlc::MAX_AHEAD_MS;
use crate::sync2::id::{Id, Key};
use crate::sync2::op::{EntKind, Intent, LogBody};
use crate::sync2::replay::{Row, replay};

/// 缓存层的表与它用到的索引（`schema.rs` 建表时一起建）。
pub(super) const DDL: &str = "
CREATE TABLE IF NOT EXISTS note_languages (
  col INTEGER NOT NULL,
  note NOT NULL,
  language TEXT NOT NULL,
  PRIMARY KEY (col, note)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS notes (
  col INTEGER NOT NULL,
  id NOT NULL,
  note_type_id NOT NULL,
  guid TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  deck_id,
  deleted_at INTEGER,
  term_key TEXT NOT NULL,
  reading_key TEXT NOT NULL,
  sort_field TEXT NOT NULL,
  tags_json TEXT NOT NULL,
  pending_decision INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  media_refs TEXT NOT NULL,
  source_kind TEXT NOT NULL,
  source_title TEXT NOT NULL,
  anki_id INTEGER NOT NULL,
  dupe_norm TEXT NOT NULL,
  source_key TEXT NOT NULL,
  PRIMARY KEY (col, id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS notes_type ON notes (col, note_type_id);
CREATE INDEX IF NOT EXISTS notes_deck ON notes (col, deck_id);
CREATE INDEX IF NOT EXISTS notes_term ON notes (col, term_key);
CREATE INDEX IF NOT EXISTS notes_pending ON notes (col) WHERE pending_decision = 1;
CREATE INDEX IF NOT EXISTS notes_anki ON notes (col, anki_id);
CREATE INDEX IF NOT EXISTS notes_dupe ON notes (col, dupe_norm);
CREATE TABLE IF NOT EXISTS cards (
  col INTEGER NOT NULL,
  id NOT NULL,
  note_id NOT NULL,
  template_id NOT NULL,
  cloze_ord INTEGER NOT NULL,
  deck_id NOT NULL,
  suspended INTEGER NOT NULL,
  buried_until_day INTEGER,
  flag INTEGER NOT NULL,
  hidden INTEGER NOT NULL,
  queue TEXT NOT NULL,
  due_day INTEGER,
  due_at INTEGER,
  scheduled_days INTEGER NOT NULL,
  reps INTEGER NOT NULL,
  lapses INTEGER NOT NULL,
  stability REAL,
  difficulty REAL,
  last_reviewed_at INTEGER,
  last_log_id,
  scheduler TEXT NOT NULL,
  note_created_at INTEGER NOT NULL,
  new_position INTEGER,
  freq_rank INTEGER,
  anki_id INTEGER NOT NULL,
  PRIMARY KEY (col, id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS cards_note ON cards (col, note_id);
-- 实体归属闸（cmd/writes_owner.rs）：按卡 ID 问别的集合有没有这张卡。col > 0 同 schema.rs 的 ent_id（只有归属闸的
-- 查询用得上）。
CREATE INDEX IF NOT EXISTS cards_id ON cards (id) WHERE col > 0;
CREATE INDEX IF NOT EXISTS cards_deck ON cards (col, deck_id);
CREATE INDEX IF NOT EXISTS cards_template ON cards (col, template_id);
CREATE INDEX IF NOT EXISTS cards_anki ON cards (col, anki_id);
CREATE INDEX IF NOT EXISTS cards_new_position ON cards
  (col, new_position IS NULL, new_position, note_created_at, id, deck_id, buried_until_day,
   queue, hidden, suspended, scheduler)
  WHERE queue = 'new' AND hidden = 0 AND suspended = 0 AND scheduler = 'fushi';
CREATE INDEX IF NOT EXISTS cards_new_freq ON cards
  (col, freq_rank IS NULL, freq_rank, new_position IS NULL, new_position, note_created_at, id, deck_id,
   buried_until_day, queue, hidden, suspended, scheduler)
  WHERE queue = 'new' AND hidden = 0 AND suspended = 0 AND scheduler = 'fushi';
CREATE INDEX IF NOT EXISTS cards_learning ON cards
  (col, COALESCE(due_at, 0), id, deck_id, buried_until_day, due_at, queue, hidden, suspended, scheduler)
  WHERE queue IN ('learning', 'relearning') AND hidden = 0 AND suspended = 0 AND scheduler = 'fushi';
CREATE INDEX IF NOT EXISTS cards_review_due ON cards
  (col, deck_id, COALESCE(due_day, 0), buried_until_day, last_reviewed_at, stability, id, due_at, due_day,
   queue, hidden, suspended, scheduler)
  WHERE queue = 'review' AND hidden = 0 AND suspended = 0 AND scheduler = 'fushi';
-- RWKV 查询行要的「最后一条保留评分」（`projection::rwkv_kept` 的最后一条，按卡行的血统算），与卡行同一次物化；
-- 没有保留评分的卡没有行。卡行删掉时由触发器一起删（`INSERT OR REPLACE` 换卡行不触发，物化随即重写这一行）。
-- 冷启动 RWKV 打分只读这张表（`cmd/training.rs` `rwkv_last`），不再逐卡重放全部历史（BUG-5525）。
CREATE TABLE IF NOT EXISTS rwkv_last (
  col INTEGER NOT NULL,
  card NOT NULL,
  at INTEGER NOT NULL,
  rating INTEGER NOT NULL,
  rtype INTEGER NOT NULL,
  PRIMARY KEY (col, card)
) WITHOUT ROWID;
CREATE TRIGGER IF NOT EXISTS cards_gone_rwkv_last AFTER DELETE ON cards BEGIN
  DELETE FROM rwkv_last WHERE col = OLD.col AND card = OLD.id;
END;
CREATE INDEX IF NOT EXISTS cards_tally ON cards
  (col, deck_id, queue, due_day, due_at, suspended, scheduler, buried_until_day)
  WHERE hidden = 0;
CREATE INDEX IF NOT EXISTS notes_source ON notes (col, source_key) WHERE deleted_at IS NULL;
CREATE TABLE IF NOT EXISTS stats (
  col INTEGER NOT NULL,
  at INTEGER NOT NULL,
  log NOT NULL,
  card NOT NULL,
  utc_offset_min INTEGER NOT NULL,
  rating INTEGER,
  kind INTEGER NOT NULL,
  duration_ms INTEGER NOT NULL,
  prev_due_day INTEGER,
  maturity_delta INTEGER NOT NULL,
  PRIMARY KEY (col, at, log)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS stats_card ON stats (col, card);
CREATE TABLE IF NOT EXISTS anki_members (
  col INTEGER NOT NULL,
  kind INTEGER NOT NULL,
  num INTEGER NOT NULL,
  canon NOT NULL,
  note NOT NULL,
  PRIMARY KEY (col, kind, num, canon)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS anki_members_note ON anki_members (col, note);
CREATE INDEX IF NOT EXISTS reg_card_key ON reg_ix (col, key) WHERE ekind = 4;
CREATE INDEX IF NOT EXISTS log_at ON log_ix (col, at);
CREATE TABLE IF NOT EXISTS cache_gen (
  col INTEGER PRIMARY KEY,
  gen INTEGER NOT NULL,
  floor INTEGER NOT NULL,
  logged INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS cache_log (
  col INTEGER NOT NULL,
  gen INTEGER NOT NULL,
  note NOT NULL,
  PRIMARY KEY (col, gen, note)
) WITHOUT ROWID;
";

/// 变更记录（[Index::cache_log_flush]）最多留这么多行；再多就从代号旧的一头删到剩一半、把下限抬到删掉的最大代号。
/// 这只是给记录本身的存储设上限：读者攒了多少要重读由读者自己判（`cmd/browse.rs` 的 `REFRESH_CAP`，同协议 3 浏览的
/// `DIRTY_CAP` 按单个会话算），跟得上的读者不会因为别人累计的写入被迫整份重读。
pub(crate) const LOG_KEEP: i64 = 20_000;

/// 缓存层的表（三张缓存表与数字 id 的成员反查表）。
const TABLES: [&str; 5] = ["note_languages", "notes", "cards", "stats", "anki_members"];

/// `derive_cfg` 里缓存配置的键。
pub const CFG_KEY: &str = "caches";

/// 各集合解析好的缓存配置（[Index::cache_config]），一个库句柄一份（`kernel.rs` `G4Core`，经 [Truth] 交给命令）。
///
/// 解析结果只取决于两样：`derive_cfg` 里的配置原文，与原文里出现的每个 ID 此刻的规范形（归一经
/// `class.rs` `canonical_text` / `canonical_key`，后者也只把键里嵌的 ID 交给前者；它们按这个会话看到的别名表与盐集合
/// 算）。所以记下原文与「原文里每个规范形状的 UUID → 它当时的规范形」，用之前在当前会话上逐个重查：两样都对得上就与
/// 现算逐字相同。失效不靠谁来通知——`cache_config_set` 改原文、远程写入 / 收段改别名表或盐集合、整层重建、写事务回滚、
/// 别的进程（Secondary）看到 Primary 的提交，都落在这两样上，不会漏掉哪条写入路径。原文里有 `\u` 转义时不记（转义
/// 拼出的 ID 不在原文的字面里，核对会漏），每次现算。
#[derive(Default)]
pub struct CfgMemo(std::sync::Mutex<HashMap<i64, Arc<CfgEntry>>>);

struct CfgEntry {
    raw: String,
    deps: Vec<(String, String)>,
    cfg: Arc<CacheConfig>,
}

impl CfgMemo {
    fn get(&self, col: i64) -> Option<Arc<CfgEntry>> {
        // 锁里只有表的进出，不跑用户代码：毒化了表也完好。
        self.0
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(&col)
            .cloned()
    }

    fn put(&self, col: i64, e: CfgEntry) {
        self.0
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .insert(col, Arc::new(e));
    }

    /// 记着的集合数（测试）。
    #[cfg(test)]
    pub(crate) fn len(&self) -> usize {
        self.0.lock().unwrap_or_else(|e| e.into_inner()).len()
    }
}

/// [raw] 字面里出现的全部规范形状 UUID（去重）；有 `\u` 转义 = None（[CfgMemo] 不记）。
fn config_ids_in(raw: &str) -> Option<BTreeSet<&str>> {
    if raw.contains("\\u") {
        return None;
    }
    const LEN: usize = 36;
    let b = raw.as_bytes();
    let mut out = BTreeSet::new();
    let mut i = 0;
    while i + LEN <= b.len() {
        let w = &b[i..i + LEN];
        let shaped = w.iter().enumerate().all(|(j, c)| match j {
            8 | 13 | 18 | 23 => *c == b'-',
            _ => c.is_ascii_digit() || (b'a'..=b'f').contains(c),
        });
        // 窗口全是 ASCII，两端都在字符边界上。
        if shaped {
            let s = &raw[i..i + LEN];
            if crate::gen4_ids::alias::strict_id(s).is_some() {
                out.insert(s);
            }
        }
        i += 1;
    }
    Some(out)
}

/// `derive_cfg` 里「缓存层按哪一版推导口径物化的」的键（文件头「缓存配置」）。值是 [CACHE_RULES] 的十进制文本；没有 =
/// 0（这个口径之前建的库）。
pub const RULES_KEY: &str = "cacheRules";

/// 缓存层推导口径修订号：同一份真相、同一份缓存配置算出的缓存行变了（规则改了）时 +1，并在这里记一行。整份物化
/// （[Index::materialize_caches]，`rebuild_all` / `rebuild_caches` 的最后一步）写下当前值；`cache_config_set`（宿主每次
/// 打开都发，`dispatch.rs`）发现库里记的不是当前值就整层重建一次——已有的新代库不必等配置变了才换上新口径。
/// 真相不动、线格式不动，所以不升 schema；不进 head 的 `derive`（摘要不含缓存行，`digest.rs`）。
///
/// - 1（K3，交接 §26 C4）：Anki 来源日志的排序键改为来源数据派生的 HLC（[log_body]、`crate::anki_import_rules`）。之前
///   新导入的 Anki 日志按操作 HLC 排：同一条 revlog 在血统两张卡上的副本各算一次、更早的 Anki 复习排到原生复习之后
///   覆盖当前排程。
/// - 2（第五波，交接 §38「第五波 导入与写接口」）：回导的外来原生日志（带 `foreignLog` 标记，Dart `_remapExtLog`）的排序键改为
///   由发生时刻派生的 HLC（`crate::anki_import_rules::derived_log_hlc`）。之前按导入时刻的操作 HLC 排：更早的外来复习排到
///   本机更晚的复习之后、改掉当前排程。
/// - 3（第六波，交接 §44「第六波 导入红测试收尾」）：同一派生加上界——外来日志的发生时刻晚于载着它的那条操作时不派生、
///   回落到操作 HLC（第五波复核修复，`derived_log_hlc` 的 `op_wall`）。2 推出时还没有这道上界，按 2 物化过的开发库里
///   带未来时刻的外来日志排在派生位置上，要重建一次才换成新口径。
/// - 4（嵌套并入的改名写入者）：按类判时改名写入者的旧上下文只换到归回证据撑得住的 seq 上界（`class.rs` 的
///   `Canon::dvv`，上界记在 `derive_cfg` 的 `alias::WRITER_UPTO_KEY`）。之前整段换：被并入两次的库里，中间那份库的
///   `{merged-…: n}` 把最初写入者名下 seq ≤ n、它其实没见过的写入判成已被覆盖（冲突变支配）。整层重建才写下上界。
/// - 5（BUG-5190 / HBK-AUDIT-203）：卡片标志按血统继承时，同一层几张前身都有记录的取生效写入最新的那张
///   （`registers::cards_group` 的 `registers::later`）。之前取卡 ID 序在前的：按 4 物化过的库里这类后继卡的
///   `flag` / `new_position` / 牌组……是按 ID 序继承的，原地重开与重建不同，要重建一次才换成新口径。
/// - 6（BUG-5476）：日志重放、卡片状态和统计以原始日志 ID 排序和选副本。规范 ID 只用于身份和引用。
/// - 7（BUG-5525）：新增 `rwkv_last`（每张卡最后一条 RWKV 保留评分，与卡行一起物化）。按 6 物化的库这张表是空的，
///   要重建一次才填上（就地升级见 [IN_PLACE_UPGRADES]）。
/// - 8（BUG-5881）：已删除笔记的 `pending_decision` 只看与删除并发的修改（`registers.rs` `pending_decision`），遗留的
///   字段冲突不再算待裁决。按 7 物化的库里这类行标着 1（就地升级见 [IN_PLACE_UPGRADES]）。
/// - 9（BUG-5943）：笔记行的 `term_key` 取生效的单词字段（registers.rs `note_type_view` 的 `te`）：没显式设、也不是
///   内置类型的笔记类型（从 Anki 导入、AnkiConnect 建的）按字段名认。按 8 物化的库里这类笔记的 `term_key` 是空的，
///   查词弹窗的复习标记与制卡查重都查不到它们。同一版 `term_key` / `reading_key` 先去掉 `<style>` / `<script>` 块再归一
///   （card_cache.rs `note_term_key`）。只有这两列变了（就地升级见 [IN_PLACE_UPGRADES]）。
/// - 10（BUG-6145）：每个笔记类型记下它的缓存签名（[TYPE_SIG_PREFIX]，`caches.rs` `TypeInfo::cache_signature`），改笔记
///   类型时签名没变就不重算这一类的笔记，只有笔记部分变了只重算笔记行里由类型派生的列（[Index::refresh_note_keys]）。
///   缓存行一行没变，按 9 物化的库只差这几条签名（就地升级见 [IN_PLACE_UPGRADES]）。
/// - 11（查词事件，docs/specs/2026-12-11-srs-rwkv-content-lookup.md）：派生层多了 `lookup_ix`（种类 16 `Lookup` 的投影）。
///   不认识种类 16 的旧版本把别的设备写的查词原样存在真相里、没投影；按 10 物化的库要从真相补上（就地升级见
///   [IN_PLACE_UPGRADES]）。缓存行一行不变。
/// - 12（BUG-6222）：统计归属（`caches.rs` `stat_groups`）在没有可见后代、也没有链尾时不再取后代里 ID 最小的：
///   没有出边的环上的卡共用同一个代表（环上每张卡连同自己一起选），血统截短（[registers::LINEAGE_MAX]）证明不了
///   哪个环没有出边的归自己；归属组也不再预填归属卡。按 11 及以前物化的库里，两张不可见卡互相继承时两张卡互选归属，
///   同一条日志进了两个组、跨组去重把赢家也删掉，这类统计行缺失。只有含环或可能截短的血统连通分量受影响（就地升级见
///   [IN_PLACE_UPGRADES]）。
/// 13：只回填带明确来源语言的笔记，不重放卡片。
/// - 14（BUG-6473）：笔记与笔记类型里类型不符的值按没写过（`registers.rs` `note_view` / `note_type_view`）。之前整个
///   当作不在：这条笔记没有缓存行、这个类型的笔记没有应有的卡（就地升级见 [IN_PLACE_UPGRADES]）。
pub const CACHE_RULES: i64 = 14;

/// 从上一版就地升到这一版要做的事（[IN_PLACE_UPGRADES]）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InPlaceStep {
    /// 只多了 `rwkv_last` 这张表（BUG-5547）：记下回填游标 [RWKV_FILL_KEY]，表由宿主分批回填（`rwkv_last_fill`）。
    RwkvLastFill,
    /// 只改了已删笔记的待裁决判据（BUG-5881）：重算标着待裁决的已删笔记（[Index::recheck_deleted_pending]）。新判据只会
    /// 把这类行从 1 变成 0，别的行逐行不变。
    DeletedPending,
    /// 只改了笔记行的 `term_key` / `reading_key`（BUG-5943）：有单词 / 读音字段的类型的笔记只重算笔记行里由类型派生
    /// 的列、只写变了的行（[Index::refresh_term_keys] → [Index::refresh_note_keys]），不碰卡行、不重放（笔记整行刷新会
    /// 连带重放它的卡，量大时与整层重建同价）。
    WordField,
    /// 只多了笔记类型的缓存签名（BUG-6145）：按此刻的笔记类型写下全部签名（[Index::write_type_signatures]），缓存行
    /// 不动。
    TypeSignatures,
    /// 只多了派生表 `lookup_ix`（查词事件）：真相里已有的种类 16 补进来（[Index::fill_lookups]），别的派生行与缓存行不变。
    LookupFill,
    /// 只改了统计归属在环 / 截短血统上的选法（BUG-6222）：只重算含环或可能截短的血统连通分量
    /// （[stat_owner_suspects] → [Index::recompute_stat_owners]，与增量收尾同一趟 [Index::cache_pass]）。别的分量走不到
    /// 改了的那一支，逐行不变。
    StatOwners,
    NoteLanguages,
    /// 只改了类型不符的值怎么读（BUG-6473）：以前因此当作不在的笔记与笔记类型，只重算它们的笔记
    /// （[Index::recheck_mistyped_values]）。别的实体没有这种值，逐行不变。
    MistypedValues,
}

/// 能就地升级的修订：`(修订号, 从上一版升到它要做的事)`，修订号严格递增（BUG-5547 / BUG-5881 / BUG-5943 / BUG-6145 /
/// 查词事件 / BUG-6222）。
///
/// 开库的 `cache_config_set`（`dispatch.rs`）见库里记的修订号落后：从它到 [CACHE_RULES] 的**每一版**都在这张表里，就在
/// 开库那一个写事务里按顺序做这几步（只碰受影响的少量行）；有任何一版不在表里，就整层重建——那一次重建要几分钟，
/// 手机上中途切后台被系统回收就整笔回滚、下次从头再来，复习页永远停在加载（反馈 gPPVTfHm1b），所以升号时先想这一版
/// 能不能写成就地升级。默认（不登记）= 整层重建，永远是对的；登记了就要有「就地升级 == 整层重建」的测试。
pub const IN_PLACE_UPGRADES: &[(i64, InPlaceStep)] = &[
    (7, InPlaceStep::RwkvLastFill),
    (8, InPlaceStep::DeletedPending),
    (9, InPlaceStep::WordField),
    (10, InPlaceStep::TypeSignatures),
    (11, InPlaceStep::LookupFill),
    (12, InPlaceStep::StatOwners),
    (13, InPlaceStep::NoteLanguages),
    (14, InPlaceStep::MistypedValues),
];

/// 从库里记的修订号 [from] 升到 [CACHE_RULES] 的就地升级步骤；有一版不在 [IN_PLACE_UPGRADES] 里（或 [from] 不比当前
/// 旧）= None，要整层重建。
pub fn in_place_path(from: i64) -> Option<Vec<InPlaceStep>> {
    if from >= CACHE_RULES {
        return None;
    }
    (from + 1..=CACHE_RULES)
        .map(|rev| {
            IN_PLACE_UPGRADES
                .iter()
                .find(|(r, _)| *r == rev)
                .map(|(_, step)| *step)
        })
        .collect()
}

/// 统计归属可能按 `CACHE_RULES` 12 之前的口径算错的卡（[InPlaceStep::StatOwners]，BUG-6222）：[edges]（「后继 →
/// 前身」链接，[Index::history_edges]）的连通分量里，含有向环的、或卡数超过血统上限 [registers::LINEAGE_MAX]（血统会
/// 截短）的，整个分量的卡。改了的那一支（`caches.rs` `stat_groups` 里「没有可见后代、也没有链尾」）只在这两种分量里
/// 走得到：血统不截短时，后代表就是全部可达的后继，无环的可达集合里总有链尾。链接按键算、不看值，是生效血统的超集，
/// 所以这里只会多算、不会漏。自环（别名归一后指向自己）不进血统，不算环。
fn stat_owner_suspects(edges: &[(Ref, Ref)]) -> BTreeSet<Ref> {
    let links: BTreeSet<(&Ref, &Ref)> = edges
        .iter()
        .filter(|(a, b)| a != b)
        .map(|(a, b)| (a, b))
        .collect();
    let nodes: BTreeSet<&Ref> = links.iter().flat_map(|(a, b)| [*a, *b]).collect();
    let index: HashMap<&Ref, usize> = nodes.iter().enumerate().map(|(i, n)| (*n, i)).collect();
    let mut parent: Vec<usize> = (0..nodes.len()).collect();
    fn find(parent: &mut [usize], mut x: usize) -> usize {
        while parent[x] != x {
            parent[x] = parent[parent[x]];
            x = parent[x];
        }
        x
    }
    // 前身 → 后继的出边与入度（Kahn 拓扑排序：剥不完的点在环上或在环下游）。
    let mut out: Vec<Vec<usize>> = vec![Vec::new(); nodes.len()];
    let mut indegree: Vec<usize> = vec![0; nodes.len()];
    for (succ, pred) in &links {
        let (s, p) = (index[succ], index[pred]);
        out[p].push(s);
        indegree[s] += 1;
        let (rs, rp) = (find(&mut parent, s), find(&mut parent, p));
        if rs != rp {
            parent[rs.max(rp)] = rs.min(rp);
        }
    }
    let mut ready: Vec<usize> = (0..nodes.len()).filter(|&i| indegree[i] == 0).collect();
    while let Some(i) = ready.pop() {
        for &s in &out[i] {
            indegree[s] -= 1;
            if indegree[s] == 0 {
                ready.push(s);
            }
        }
    }
    let mut size: HashMap<usize, usize> = HashMap::new();
    let mut cyclic: HashSet<usize> = HashSet::new();
    for (i, left) in indegree.iter().enumerate() {
        let r = find(&mut parent, i);
        *size.entry(r).or_default() += 1;
        if *left > 0 {
            cyclic.insert(r);
        }
    }
    nodes
        .iter()
        .enumerate()
        .filter(|(i, _)| {
            let r = find(&mut parent, *i);
            cyclic.contains(&r) || size[&r] > registers::LINEAGE_MAX
        })
        .map(|(_, n)| (*n).clone())
        .collect()
}

/// `derive_cfg` 里「`rwkv_last` 还没回填完」的键（BUG-5547）。值 = 已回填到的卡（`cards` 主键序最后一张的规范 ID
/// 文本；空串 = 还没开始）；没有这一行 = 表是完整的。整份物化（[Index::materialize_caches]）填满了整张表，同时删掉它。
pub const RWKV_FILL_KEY: &str = "rwkvLastFill";

/// `derive_cfg` 里笔记类型缓存签名的键前缀（BUG-6145）：`typeSig/<规范笔记类型 ID>` →
/// `<CACHE_RULES>:{"note":<笔记部分>,"cards":<卡部分>}`（`caches.rs` `TypeInfo::cache_signature`，[stored_type_sig]；
/// 定义不在 / 不成形的类型不记）。
///
/// 不变式：记着签名的类型，这一类每条笔记的缓存行都是按与这个签名相同的 `TypeInfo` 算的。
/// 在笔记输入的规范化规则也不变时（字段 / 模板别名挪动见 [Index::moved_definition_types]），改了笔记类型之后两部分
/// 都没变 = 这一类的笔记行与卡行一行都不会变，[Index::refresh_caches] 不把它们重算；只有笔记部分变了 = 只有笔记行里
/// 由类型派生的几列会变，只重算这几列（[Index::refresh_note_keys]）；卡部分变了（或记着的值认不出）= 整类重算。维护它的只有三处：整份物化
/// （[Index::materialize_caches]，先清空再全写）、增量收尾（[Index::refresh_caches]，重算了这一类就写新签名）、就地
/// 升级（[InPlaceStep::TypeSignatures]，全写）。没有签名 = 不知道，照旧整类重算再写下。签名是这个集合自己的派生
/// 状态：换绑空集合（`identity.rs` `rebind_empty`）不带过去。
pub const TYPE_SIG_PREFIX: &str = "typeSig/";

/// 笔记类型 [t]（规范 ID）的签名在 `derive_cfg` 里的键。
pub(crate) fn type_sig_key(t: &Ref) -> String {
    format!("{TYPE_SIG_PREFIX}{}", t.text())
}

/// 签名 [sig] 记进 `derive_cfg` 的值（[TYPE_SIG_PREFIX]）：带上 [CACHE_RULES]，升修订号让旧签名全部认不出。
fn stored_type_sig(sig: &CacheSignature) -> String {
    format!(
        "{CACHE_RULES}:{}",
        json!({"note": sig.note, "cards": sig.cards})
    )
}

/// 记着的签名与此刻的比出来要重算多少（[Index::refresh_caches]）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SigChange {
    /// 两部分都没变：一行都不变。
    Same,
    /// 只有笔记部分变了：只重算笔记行里由类型派生的列（[Index::refresh_note_keys]）。
    NoteKeys,
    /// 卡部分变了，或记着的值认不出（没有、别的修订号、格式不对）：整类重算。
    Cards,
}

fn type_sig_change(stored: Option<&str>, sig: &CacheSignature) -> SigChange {
    let prefix = format!("{CACHE_RULES}:");
    let Some(old) = stored
        .and_then(|v| v.strip_prefix(&prefix))
        .and_then(|v| serde_json::from_str::<Value>(v).ok())
    else {
        return SigChange::Cards;
    };
    match (old.get("note"), old.get("cards")) {
        (Some(note), Some(cards)) if *cards == sig.cards => {
            if *note == sig.note {
                SigChange::Same
            } else {
                SigChange::NoteKeys
            }
        }
        _ => SigChange::Cards,
    }
}

/// 清掉一个集合的全部笔记类型签名（[TYPE_SIG_PREFIX] 开头的键；按主键区间删，`'/'` 的下一个字符是 `'0'`）。
pub(crate) const CLEAR_TYPE_SIGS_SQL: &str =
    "DELETE FROM derive_cfg WHERE col = ?1 AND key >= 'typeSig/' AND key < 'typeSig0'";

/// [Index::recheck_deleted_pending] 取的笔记：缓存行标着待裁决、又已删除的（走部分索引 `notes_pending`）。
pub(crate) const RECHECK_DELETED_PENDING_SQL: &str =
    "SELECT id FROM notes WHERE col = ?1 AND pending_decision = 1 AND deleted_at IS NOT NULL";

/// [Index::log_class_rep] 每个成员一次的点查（走 `log_id (col, id, k)`；查询计划测试用同一份）。
/// 一张原值卡（`?2`）的 `win = 1` 日志行，按 (发生时刻, 操作主键)：(操作主键, 发生时刻, 规范日志 ID, 这个规范日志 ID 的别名类
/// 里有没有别的成员)。规范 ID 与成员的口径同 [Index::canonical] / [Index::members]（`alias_ix`；不是 UUID 的引用不在表里，
/// 就是它自己）。[Index::card_logs] 用；查询计划测试在 `cmd/training_tests.rs` 的 `fingerprint_tail_and_scan_statements_use_the_arrival_order`。
pub(crate) const CARD_LOGS_SQL: &str = "SELECT l.k, l.at, COALESCE(a.canon, l.id), \
     EXISTS(SELECT 1 FROM alias_ix x WHERE x.col = l.col AND x.canon = COALESCE(a.canon, l.id) \
     AND x.canon != x.id) \
     FROM log_ix l LEFT JOIN alias_ix a ON a.col = l.col AND a.id = l.id \
     WHERE l.col = ?1 AND l.card = ?2 AND l.win = 1 ORDER BY l.at, l.k";

/// 规范日志 ID `?2` 的别名类里每个成员的 `win = 1` 行：(操作主键, 发生时刻, 卡)。成员的口径同 [Index::members]
/// （`alias_ix` 里 `canon = ?2 AND canon != id` 的，加上它自己）。[Index::log_class_rep] 用。
pub(crate) const LOG_REP_SQL: &str = "SELECT k, at, card FROM log_ix WHERE col = ?1 AND id = ?2 AND win = 1 \
     UNION ALL SELECT l.k, l.at, l.card FROM alias_ix a \
     JOIN log_ix l ON l.col = a.col AND l.id = a.id AND l.win = 1 \
     WHERE a.col = ?1 AND a.canon = ?2 AND a.canon != a.id";

/// 一批碰到的东西里缓存层要重看的（[Index::settle] 边判边记，收尾时 [Index::refresh_caches] 用掉）。
#[derive(Default, Debug)]
pub(crate) struct Dirt {
    /// (实体种类, 实体)：内容操作、寄存器状态、标签、日志碰过的。
    pub(super) entities: BTreeSet<(i64, Ref)>,
    /// 只写了标志键（[CARD_FLAG_KEYS]）的卡：排程、统计、归属组都不变，只重算卡行里那几列
    /// （[Index::refresh_card_flags]），不重放日志。同一张卡也在 [Dirt::entities] 里时按那边整张重算。
    card_flags: BTreeSet<Ref>,
    /// 身份记录进出过的 ID（种类到用时再查）。
    pub(super) ids: BTreeSet<Ref>,
    /// 本批改过的定义键和所属类型，包括已从索引移除的（BUG-6153）。
    definitions: BTreeSet<(Ref, Vec<u8>)>,
    /// 旧闭包变了：不带旧戳的写入「见过谁」可能变了，有活着的删除的笔记要重看「待裁决」。
    pub(super) closure: bool,
}

impl Dirt {
    pub(super) fn entity(&mut self, ekind: i64, ent: &Ref) {
        self.entities.insert((ekind, ent.clone()));
    }

    /// 一个寄存器（写入落库、状态重判变了）要让缓存层重看什么：笔记类型只看影响缓存行的键（协议 3
    /// `note_type_key_affects_caches` 同一条规则：名字、CSS、字段说明只在渲染 / 编辑时读，不进笔记 / 卡行）；卡的标志键
    /// 只重算标志列（[Dirt::card_flags]）；别的一律重看整个实体。笔记类型脏了就要把这一类的全部笔记重算（[Index::refresh_caches]），所以这几个键不能记脏（H5 读放大）。
    pub(super) fn register(&mut self, r: &Reg) -> Result<(), String> {
        if r.ekind == EntKind::NoteType as i64 {
            let key = read_edit_key(&mut Reader::new(&r.key))
                .map_err(|e| format!("gen4 cache: register key: {e}"))?;
            if key.starts_with("fieldDef/") || key.starts_with("tmplDef/") {
                self.definitions.insert((r.ent.clone(), r.key.clone()));
            }
            if !note_type_key_affects_caches(&key) {
                return Ok(());
            }
        }
        if r.ekind == EntKind::Card as i64 {
            let key = read_edit_key(&mut Reader::new(&r.key))
                .map_err(|e| format!("gen4 cache: register key: {e}"))?;
            if CARD_FLAG_KEYS.contains(&key.as_str()) {
                self.card_flags.insert(r.ent.clone());
                return Ok(());
            }
        }
        self.entity(r.ekind, &r.ent);
        Ok(())
    }

    pub(super) fn registers(&mut self, regs: &BTreeSet<Reg>) -> Result<(), String> {
        for r in regs {
            self.register(r)?;
        }
        Ok(())
    }

    /// 收尾时一批碰过的实体（`Index::touched`，扣住 / 清除按它重看）：笔记类型与卡不从这里记脏——它们被碰过只因为写入
    /// （由 [Dirt::register] 按键判）、日志与清除（`derive.rs` 落 `Log` / `Purge` 时直接记）或重判（同
    /// [Dirt::register]），各自已记；从这里再记一遍就分不出「只写了标志键」。
    pub(super) fn touched(&mut self, ents: &BTreeSet<(i64, Ref)>) {
        for (ekind, ent) in ents {
            if *ekind != EntKind::NoteType as i64 && *ekind != EntKind::Card as i64 {
                self.entity(*ekind, ent);
            }
        }
    }
}

/// 一条笔记应有的一张卡（笔记那边算好的列）。
struct Plan {
    note: Ref,
    template: Ref,
    ord: i64,
    hidden: bool,
    created: i64,
    freq: Option<i64>,
    note_deck: Option<String>,
}

/// 一条日志（规范日志 ID 的代表）在缓存层的样子（读命令 `cmd/` 也读它）。
pub(super) struct LogIn {
    pub(super) json: String,
    pub(super) server_time: Option<i64>,
    intent: Intent,
    /// 代表这条日志的操作主键（`log_ix.k`；本机落库序另在 `log_seq`，`cmd/training.rs` 文件头「rowid」）。
    pub(super) k: i64,
    /// 日志上记的笔记（原值，未归一；协议 3 `sync2_log_meta.note_id`）。用到的地方自己归一，缓存层的重放不付这份代价。
    pub(super) note: Option<Ref>,
    /// 日志上记的卡（原值，未归一）：重放的 fuzz 种子（`sync2/replay.rs` [Row::seed_card]）。[json] 里的 `card` 已归一成
    /// 规范卡；种子跟着换的话，带盐的存量日志迁移后到期日会变。
    seed_card: String,
    pub(super) order_id: Option<String>,
    /// 重建时抄来的 HLC 原文（[LogSource::hlc]）；[json] 里的是排序用的（[bounded_hlc]）。
    source_hlc: Option<String>,
}

impl LogIn {
    pub(super) fn replay_row(&self) -> Row<'_> {
        Row {
            json: &self.json,
            server_time: self.server_time,
            intent: self.intent.clone(),
            seed_card: Some(&self.seed_card),
            order_id: self.order_id.as_deref(),
        }
    }

    pub(super) fn stored(&self) -> StoredLog<'_> {
        (&self.json, self.server_time, None, self.order_id.as_deref())
    }
}

/// 一条日志操作解出来的内容与它的来历（投影行的输入）。
pub(super) struct LogSrc {
    pub(super) log: Log4,
    pub(super) wall: i64,
    pub(super) logical: u32,
    pub(super) device: Id,
    /// 重建时抄来的来历（已从 `log` 的 `extra` 里拿掉、放回字段）；别的集合里全空。
    pub(super) source: LogSource,
}

/// 一条日志的投影行：拼好了的，或只差纯计算的（[Index::log_job]）。
enum LogJob {
    Done(LogIn),
    Raw {
        k: i64,
        src: Arc<LogSrc>,
        /// 这条日志里的 ID → 规范 ID。
        ids: Vec<([u8; 16], Ref)>,
    },
}

impl LogJob {
    fn finish(self) -> Result<LogIn, String> {
        match self {
            LogJob::Done(l) => Ok(l),
            LogJob::Raw { k, src, ids } => {
                // 嵌着的 ID 都是规范 ID（没有带盐存量的库全是这样）：投影行归一前后是同一份，不逐键重拼。
                if ids.iter().all(|(b, c)| *c == Ref::Uuid(*b)) {
                    return Ok(log_line(k, &src, log_wire(&src), None));
                }
                let text = |s: &str| -> Result<String, String> {
                    let Some(id) = strict_id(s) else {
                        return Ok(s.to_owned());
                    };
                    ids.iter()
                        .find(|(b, _)| *b == id.0)
                        .map(|(_, c)| c.text())
                        .ok_or_else(|| format!("gen4 cache: log row {k} embeds an unresolved id"))
                };
                log_in(k, &src, &text, &|s| key_ids_by(s, &text))
            }
        }
    }
}

/// 一段 JSON 文本里可能嵌着 UUID 形的 ID（宁多不漏：带转义的一律算可能）。
fn may_embed_id(json: &str) -> bool {
    let b = json.as_bytes();
    b.contains(&b'\\')
        || b.windows(24)
            .any(|w| w[8] == b'-' && w[13] == b'-' && w[18] == b'-' && w[23] == b'-')
}

/// 一条日志的投影行（协议 3 `log_row` 同一份拼法）；[text] / [key] 归一嵌着的 ID 与修改键。
fn log_in(k: i64, src: &LogSrc, text: IdText<'_>, key: IdText<'_>) -> Result<LogIn, String> {
    #[cfg(test)]
    super::derive::cost::bump(&super::derive::cost::LOG_ROWS);
    let row = log_wire(src);
    // 日志 ID、卡、笔记、`revokes` 归一（文件头「别名」第 3 条）：重放与统计读的是规范 ID。
    let canonical_row = json_ids_by(&row, text, key)?;
    let original_id = &row["id"];
    let order_id = original_id
        .as_str()
        .filter(|_| original_id != &canonical_row["id"])
        .map(str::to_owned);
    Ok(log_line(k, src, canonical_row, order_id))
}

/// 一条日志的投影行，ID 还是原值。投影行里的 profile 只是协议 3 的分区列，读侧不用；集合内取常量。
fn log_wire(src: &LogSrc) -> Value {
    log_json("", &log_body(src.log.clone(), src.wall), || {
        format!("{}:{}:{}", src.wall, src.logical, src.device.text())
    })
}

/// 归一好的投影行 [row] 连同这条日志的其余列。
fn log_line(k: i64, src: &LogSrc, row: Value, order_id: Option<String>) -> LogIn {
    let l = &src.log;
    LogIn {
        json: canonical(&row),
        server_time: l.server_time,
        intent: l.intent.clone(),
        k,
        note: l.note.as_ref().map(Ref::of),
        seed_card: match &src.source.card {
            Some(c) => c.clone(),
            None => Ref::of(&l.card).text(),
        },
        order_id: order_id.or_else(|| src.source.id.clone()),
        source_hlc: src.source.hlc.clone(),
    }
}

/// 一张卡（规范 ID）进血统计算的输入。
struct CardIn {
    card: String,
    lines: Vec<(String, Option<i64>)>,
    logs: Vec<LogJob>,
}

/// 有行的卡：这一批笔记算好的，或（增量时）已有行、笔记没动的——那些列沿用行里的（协议 3 `flush_cards` 同）。
struct Target {
    card: Ref,
    note: Ref,
    template: Ref,
    ord: i64,
    hidden: bool,
    created: i64,
    freq: Option<i64>,
    note_deck: Option<String>,
}

/// 若干个完整的连通分量：读好了、只差纯计算的（[CacheJob::compute]），可以放到别的线程上算。
#[derive(Default)]
struct CacheJob {
    batch: Vec<Ref>,
    cards: Vec<CardIn>,
    targets: Vec<Target>,
}

/// [CacheJob] 算出来的：要写的卡行与统计行。
struct CacheOut {
    batch: Vec<Ref>,
    /// 卡行的来历、原料、最后一条 RWKV 保留评分。
    cards: Vec<(Target, Material, Option<(i64, i64, i64)>)>,
    visible: HashSet<String>,
    note_of: HashMap<String, String>,
    /// 归属卡 → 它名下的统计行。
    stats: Vec<(String, Vec<history::StatRow>)>,
}

/// 交给一个线程算的一份至少这么多张卡（[Index::cache_comps]）：再小，起线程的开销就不划算了。
const CARDS_PER_JOB: usize = 64;

/// 统计去重要跨批看的东西（全量重建时一批一个或几个连通分量）。
#[derive(Default)]
struct StatAcc {
    keys: Vec<AnkiStatKey>,
    owners: Vec<String>,
    visible: HashSet<String>,
    note_of: HashMap<String, String>,
    at_of: HashMap<String, i64>,
}

/// 算着、等着写的至多这么多份（[Index::cache_comps]）。
const JOBS: usize = 8;

/// 一趟要写的卡不少于这么多才停触发器（[Index::cache_pass_with]）：停、装回临时触发器有固定开销，作答一张卡不值得。
const QUIET_CARDS: usize = 256;

/// 停着触发器写下的缓存行里该记给常驻读侧状态的：卡行、统计行的发生时刻。
#[derive(Default)]
struct Wrote {
    cards: Vec<Ref>,
    at: BTreeSet<i64>,
}

/// 别名表一次收尾里变了的 ID（连同它们前后的规范 ID）超过这么多就整层重建，不逐个找引用它们的行（[Index::moved_rows]
/// 每个 ID 扫一遍三张表；盐集合变了这类情形整张别名表都会动）。
/// 扣住（`weigh.rs` `weigh_rest`）用同一个阈值：多了就与重建一样看全部有删除的实体。
pub(super) const MOVES_IN_PLACE: usize = 256;

/// 一批卡的血统（`Index::lineage`）：卡 ID（文本）→ 活着的修改行 / 重放写回的日志 / 生效的前身 / 后继。
struct Lineage {
    lines: BTreeMap<String, Vec<(String, Option<i64>)>>,
    logs: HashMap<String, Vec<LogIn>>,
    preds: HashMap<String, Vec<String>>,
    succs: HashMap<String, Vec<String>>,
}

/// 「前身 → 后继」链接（`historyFrom/` 键、不看值）：按卡按需查，查过的记下。
#[derive(Default)]
struct Links {
    succ: HashMap<Ref, Vec<Ref>>,
    pred: HashMap<Ref, Vec<Ref>>,
}

/// [Index::link_closure] 沿哪一边走。
#[derive(Clone, Copy, PartialEq)]
enum Way {
    Succ,
    Pred,
    Both,
}

/// 各卡活着的修改行 → `registers::card_lineage_flags` 的输入。
fn stored_edits<'a>(
    lines: impl IntoIterator<Item = (&'a String, &'a Vec<(String, Option<i64>)>)>,
) -> Vec<(String, Vec<StoredEdit<'a>>)> {
    lines
        .into_iter()
        .map(|(c, ls)| {
            (
                c.clone(),
                ls.iter().map(|(j, s)| (j.as_str(), *s, None)).collect(),
            )
        })
        .collect()
}

fn key_bytes(key: &str) -> Vec<u8> {
    let mut w = Writer::new();
    write_edit_key(&mut w, key);
    w.into_vec()
}

/// 修改键里 `historyFrom/` 后面的卡 ID。
pub(super) fn history_from(key: &[u8]) -> Result<Option<String>, String> {
    let k = read_edit_key(&mut Reader::new(key)).map_err(|e| format!("gen4 cache: {e}"))?;
    Ok(k.strip_prefix("historyFrom/").map(str::to_owned))
}

fn ref_of(text: &str) -> Ref {
    Ref::of(&Key::of(text))
}

/// 复习库重建（`cmd/collection_rebuild.rs`）搬过来的日志在 `extra` 里带的来历：这条日志原来排序与重放用、又不在规范形日志
/// 里的四样。新集合里每条日志都是本机一个作者新写的，不带它们的话：同一事件的副本不再有相同的 HLC、会被算两次；按服务器
/// 时刻钳位的顺序会变；带盐存量卡的 fuzz 种子（原值卡 ID）换掉、到期日会变。
///
/// **不可信**：它随同步 / 导入来，却能指定这条日志排在哪。所以只在重建出来的集合里认（[Index::rebuilt]；别的集合里它只是
/// `extra` 里一个没用的键），且排序用的时刻最多比载着它的那条操作晚 [MAX_AHEAD_MS]（[bounded_hlc]，与收远端操作时本机时钟
/// 肯跟多远同一个上限）——否则一条伪造的「未来」日志会排在此后本机所有复习之后，把排程钉死。超出的按上限排、彼此仍按原来的
/// 先后；原文照记（[LogIn::source]）：真有设备的时钟快过几年时，内容摘要不能因此两边不同。
#[derive(Clone, Debug, Default, PartialEq)]
pub(super) struct LogSource {
    /// 作者给的 HLC（`物理:计数:写入者`）。
    pub(super) hlc: Option<String>,
    pub(super) server_time: Option<i64>,
    /// 原值卡 ID（与规范卡不同时）。
    pub(super) card: Option<String>,
    /// 原值日志 ID（与规范日志 ID 不同时）。
    pub(super) id: Option<String>,
}

/// [LogSource] 在 `extra` 里的键。
const LOG_SOURCE_KEY: &str = "srsRebuiltFrom";

impl LogSource {
    /// 写命令 / 导入给的 `extra` 里不许带来历：它能指定排序用的 HLC，只有重建自己写得出。
    pub(super) fn strip(extra: &str) -> Option<String> {
        if !extra.contains(LOG_SOURCE_KEY) {
            return None;
        }
        let Ok(Value::Object(mut m)) = serde_json::from_str::<Value>(extra) else {
            return None;
        };
        m.remove(LOG_SOURCE_KEY)?;
        Some(canonical(&Value::Object(m)))
    }

    /// 取出 [l] 带的来历（没有 / HLC 解析不了 = 全空），把 HLC / 服务器时刻放回字段、键从 `extra` 里拿掉：之后与承袭的日志同一条
    /// 路。[op_wall]：载着它的操作 HLC 的物理时刻。只对重建出来的集合调（[Index::rebuilt]）。
    pub(super) fn take(l: &mut Log4, op_wall: i64) -> LogSource {
        if !l.extra.contains(LOG_SOURCE_KEY) {
            return LogSource::default();
        }
        let Ok(Value::Object(mut extra)) = serde_json::from_str::<Value>(&l.extra) else {
            return LogSource::default();
        };
        let Some(v) = extra.remove(LOG_SOURCE_KEY) else {
            return LogSource::default();
        };
        let text = |k: &str| v[k].as_str().map(str::to_owned);
        let out = LogSource {
            hlc: text("hlc"),
            server_time: v["st"].as_i64(),
            card: text("card"),
            id: text("id"),
        };
        l.extra = canonical(&Value::Object(extra));
        match &out.hlc {
            Some(h) => match bounded_hlc(h, op_wall) {
                Some(h) => l.hlc = Some(StampHlc::of(&h)),
                None => return LogSource::default(),
            },
            None if v["hlc"].is_null() => {}
            None => return LogSource::default(),
        }
        l.server_time = out.server_time.or(l.server_time);
        out
    }

    /// 把来历写进 [l] 的 `extra`（原来就有的换掉），清掉原生日志不能带的两个字段。
    pub(super) fn put(&self, l: &mut Log4) {
        let mut extra = match serde_json::from_str::<Value>(&l.extra) {
            Ok(Value::Object(m)) => m,
            _ => Map::new(),
        };
        let mut v = json!({});
        for (k, x) in [("hlc", &self.hlc), ("card", &self.card), ("id", &self.id)] {
            if let Some(x) = x {
                v[k] = json!(x);
            }
        }
        if let Some(st) = self.server_time {
            v["st"] = json!(st);
        }
        extra.insert(LOG_SOURCE_KEY.to_owned(), v);
        l.extra = canonical(&Value::Object(extra));
        l.hlc = None;
        l.server_time = None;
    }
}

/// 来历里的 HLC [text] 在排序里用的样子（None = 解析不了）：物理时刻比 [op_wall] 晚过 [MAX_AHEAD_MS] 的换成
/// `上限:超出多少:写入者`。同一事件的副本（HLC 相同、同一笔写下）换出来仍相同，不同的仍按原来的先后。
fn bounded_hlc(text: &str, op_wall: i64) -> Option<String> {
    let (p, c, w) = crate::history::parse_hlc(text).ok()?;
    let cap = op_wall.saturating_add(MAX_AHEAD_MS);
    if p <= cap {
        return Some(text.to_owned());
    }
    let over = p.saturating_sub(cap).saturating_mul(1 << 16);
    Some(format!("{cap}:{}:{w}", over.saturating_add(c)))
}

impl LogIn {
    /// 这条日志的来历（重建时抄过去；自己就是抄来的 = 原文）与它排序键里的物理时刻。
    pub(super) fn source(&self) -> Result<(LogSource, i64), String> {
        let row: Value = serde_json::from_str(&self.json).map_err(|e| e.to_string())?;
        let hlc = match &self.source_hlc {
            Some(h) => h.clone(),
            None => row["hlc"].as_str().unwrap_or_default().to_owned(),
        };
        let physical = crate::history::parse_hlc(&hlc).map_or(0, |(p, ..)| p);
        Ok((
            LogSource {
                hlc: Some(hlc),
                server_time: self.server_time,
                card: Some(self.seed_card.clone())
                    .filter(|c| Some(c.as_str()) != row["card"].as_str()),
                id: self.order_id.clone(),
            },
            physical,
        ))
    }
}

/// 一条日志的排序 HLC（文本）；None = 用载着它的那条操作自己的 HLC（[op_wall] 是它的物理时刻，外来日志派生排序键的
/// 上界，[derived_log_hlc]）。拼投影行（[log_body]）与训练集直读（`training_logs.rs`）共用这一份。
pub(super) fn log_order_hlc(l: &Log4, op_wall: i64) -> Option<String> {
    // 承袭的日志带作者给的旧 HLC；原生日志没有，排序键回落到操作自己的 HLC（[Index::log_at]）——Anki 来源与回导的外来
    // 原生日志除外：它们的 HLC 由来源数据派生（铁律 C，`crate::anki_import_rules` [derived_log_hlc]）。协议 3 的卡片历史
    // 规则（`crate::history`）靠它把同一条 revlog 落在血统里几张卡上的副本归成一个事件、把更早的 Anki / 外来复习排在
    // 更晚的原生复习之前。
    match &l.hlc {
        Some(h) => Some(h.text()),
        None => derived_log_hlc(&l.origin, &l.kind, l.anki_id, l.at, &l.extra, op_wall),
    }
}

/// [op_wall] 见 [log_order_hlc]。
fn log_body(l: Log4, op_wall: i64) -> LogBody {
    let legacy_hlc = log_order_hlc(&l, op_wall);
    LogBody {
        id: l.id,
        card: l.card,
        note: l.note,
        kind: l.kind,
        rating: l.rating,
        revokes: l.revokes,
        at: l.at,
        ts: l.ts,
        origin: l.origin,
        rtype: l.rtype,
        dur: l.dur,
        params: l.params,
        alg: l.alg,
        utc_off: l.utc_off,
        rollover: l.rollover,
        anki_id: l.anki_id,
        fv: l.fv,
        intent: l.intent,
        res: l.res,
        extra: l.extra,
        legacy_hlc,
        legacy_server_time: l.server_time,
    }
}

fn is_anki_review(l: &Log4) -> bool {
    l.origin == "anki" && (l.kind == "review" || l.kind == "manual")
}

impl<'t, 'c> Index<'t, 'c> {
    // ------------------------------------------------------------ 别名的接缝

    /// 一个 ID 的规范 ID（设计 §5.3，别名表 `alias.rs` [Index::canonical]）。
    pub fn canon(&self, id: &Ref) -> Result<Ref, String> {
        self.canonical(id)
    }

    /// 一个 ID 所在的别名类：规范 ID 在前，其后是归到它的、出现过的原值 ID（升序）。
    pub fn class_of(&self, id: &Ref) -> Result<Vec<Ref>, String> {
        let canon = self.canonical(id)?;
        let mut out = vec![canon.clone()];
        out.extend(self.members(&canon)?.into_iter().filter(|m| *m != canon));
        Ok(out)
    }

    /// 文本形式的 ID（嵌在修改键 / 值里的）的规范形。
    pub fn canon_text(&self, text: &str) -> Result<String, String> {
        Ok(self.canon(&ref_of(text))?.text())
    }

    // ------------------------------------------------------------ 入口

    /// 这个集合的缓存配置（已按规范 ID 归一）；没设 = None（缓存层没物化，三张表这个集合没有行）。会话带着库句柄的
    /// [CfgMemo] 时，核对得上就用记着的那份（[CfgMemo] 文档），否则现算并记下。
    pub(crate) fn cache_config(&self) -> Result<Option<Arc<CacheConfig>>, String> {
        let Some(text) = self.t.derive_cfg(self.col, CFG_KEY)? else {
            return Ok(None);
        };
        let memo = self.t.cfg_memo();
        if let Some(e) = memo.and_then(|m| m.get(self.col)) {
            if e.raw == text && self.cfg_deps_hold(&e.deps)? {
                return Ok(Some(e.cfg.clone()));
            }
        }
        let v: Value =
            serde_json::from_str(&text).map_err(|e| format!("gen4 cache: bad config: {e}"))?;
        // 配置里的 ID 是宿主给的，可能是带盐的存量 ID、也可能没在操作里出现过：按规范 ID 物化之前先归一（文件头「别名」）。
        let cfg = Arc::new(CacheConfig::parse(&self.canonical_config(&v)?)?);
        if let Some(m) = memo {
            if let Some(ids) = config_ids_in(&text) {
                let mut deps = Vec::with_capacity(ids.len());
                for id in ids {
                    deps.push((id.to_owned(), self.canonical_text(id)?));
                }
                m.put(
                    self.col,
                    CfgEntry {
                        raw: text,
                        deps,
                        cfg: cfg.clone(),
                    },
                );
            }
        }
        Ok(Some(cfg))
    }

    /// [CfgMemo] 记下的「ID → 规范形」此刻是否仍然成立。
    fn cfg_deps_hold(&self, deps: &[(String, String)]) -> Result<bool, String> {
        for (id, canon) in deps {
            if self.canonical_text(id)? != *canon {
                return Ok(false);
            }
        }
        Ok(true)
    }

    /// 只重建缓存层（缓存配置变了之后调；索引不动）。在调用方的事务里。
    pub fn rebuild_caches(&mut self) -> Result<Settled, String> {
        self.writing()?;
        for table in TABLES {
            self.t
                .conn()
                .execute(&format!("DELETE FROM {table} WHERE col = ?1"), [self.col])
                .map_err(sql)?;
        }
        let mut out = Settled::default();
        self.materialize_caches(&mut out)?;
        Ok(out)
    }

    /// 整份物化（[Index::rebuild_all] 的最后一步；表已经清空）。
    pub(super) fn materialize_caches(&mut self, out: &mut Settled) -> Result<(), String> {
        self.dirt = Dirt::default();
        self.alias_moves.clear();
        self.writers_moved = false;
        self.cache_touched.clear();
        self.cache_log_flush(true)?;
        let Some(cfg) = self.cache_config()? else {
            return Ok(());
        };
        let notes: BTreeSet<Ref> = {
            let mut stmt = self
                .t
                .conn()
                .prepare_cached("SELECT id FROM ent_ix WHERE col = ?1 AND kind = ?2 AND win = 1")
                .map_err(sql)?;
            let rows = stmt
                .query_map(params![self.col, EntKind::Note as i64], |r| {
                    r.get::<_, Ref>(0)
                })
                .map_err(sql)?;
            let mut out = BTreeSet::new();
            for r in rows {
                out.insert(self.canon(&r.map_err(sql)?)?);
            }
            out
        };
        self.cache_pass(&cfg, notes, BTreeSet::new(), true, out)?;
        self.write_type_signatures_with(&cfg)?;
        // 整份物化完：这一层是按当前推导口径建的（[CACHE_RULES]）。
        self.t
            .set_derive_cfg(self.col, RULES_KEY, Some(&CACHE_RULES.to_string()))?;
        // `rwkv_last` 随卡行整份填满了：分批回填（BUG-5547）没做完的也不用再做。
        self.t.set_derive_cfg(self.col, RWKV_FILL_KEY, None)?;
        Ok(())
    }

    /// 分批物化（[Index::rebuild_caches] 的小事务版，`cmd/collection_rebuild.rs` 建新集合时用：没有人在读的集合，不必一口气
    /// 占着写锁做完）：先 [Index::cache_slices_begin]，再把 [Index::cache_worklist] 的笔记与卡分批交给 [Index::cache_slice]，
    /// 最后 [Index::cache_slices_end]。各一个事务；派生索引在这期间不能变。没做完就断了的从头来。
    pub(super) fn cache_slices_begin(&mut self) -> Result<(), String> {
        self.writing()?;
        for table in TABLES {
            self.t
                .conn()
                .execute(&format!("DELETE FROM {table} WHERE col = ?1"), [self.col])
                .map_err(sql)?;
        }
        Ok(())
    }

    /// 要物化的全部：(笔记, 卡)，规范 ID、升序。卡是操作里出现过的那些——笔记应有的卡随笔记算，这里带上没有笔记的。
    pub(super) fn cache_worklist(&self) -> Result<(Vec<Ref>, Vec<Ref>), String> {
        let list = |q: &str| -> Result<Vec<Ref>, String> {
            let mut stmt = self.t.conn().prepare_cached(q).map_err(sql)?;
            let rows = stmt
                .query_map([self.col], |r| r.get::<_, Ref>(0))
                .map_err(sql)?;
            let mut out = BTreeSet::new();
            for r in rows {
                out.insert(self.canon(&r.map_err(sql)?)?);
            }
            Ok(out.into_iter().collect())
        };
        let (note, card) = (EntKind::Note as i64, EntKind::Card as i64);
        Ok((
            list(&format!(
                "SELECT id FROM ent_ix WHERE col = ?1 AND kind = {note} AND win = 1"
            ))?,
            list(&format!(
                "SELECT id FROM ent_ix WHERE col = ?1 AND kind = {card} AND win = 1 \
                 UNION SELECT ent FROM reg_ix WHERE col = ?1 AND ekind = {card} \
                 UNION SELECT card FROM log_ix WHERE col = ?1"
            ))?,
        ))
    }

    pub(super) fn cache_slice(
        &mut self,
        notes: BTreeSet<Ref>,
        cards: BTreeSet<Ref>,
    ) -> Result<(), String> {
        self.writing()?;
        let Some(cfg) = self.cache_config()? else {
            return Ok(());
        };
        self.cache_pass(&cfg, notes, cards, false, &mut Settled::default())?;
        self.cache_touched.clear();
        Ok(())
    }

    pub(super) fn cache_slices_end(&mut self) -> Result<(), String> {
        self.writing()?;
        self.cache_log_flush(true)?;
        let Some(cfg) = self.cache_config()? else {
            return Ok(());
        };
        self.write_type_signatures_with(&cfg)?;
        self.t
            .set_derive_cfg(self.col, RULES_KEY, Some(&CACHE_RULES.to_string()))?;
        self.t.set_derive_cfg(self.col, RWKV_FILL_KEY, None)?;
        Ok(())
    }

    /// 收尾（[Index::settle] 的最后一步）：只重算这一批碰到的。别名表还没重算（[Index::hold_aliases] 攒着）时不动、
    /// 攒着的东西留到别名表重算之后的那次收尾：缓存行按规范 ID 建，拿旧别名表算出来的行是错的。
    pub(super) fn refresh_caches(&mut self, out: &mut Settled) -> Result<(), String> {
        if self.aliases_stale() {
            return Ok(());
        }
        // 别名表已经收尾、缓存层只读它：这一趟里查过的记着（标脏的卡 / 寄存器里反复是同几个 ID）。
        let asks = self.dirt.entities.len() + self.dirt.ids.len();
        self.pass_memo = Some(RefCell::new(self.alias_memo(asks)?));
        let done = self.refresh_caches_with(out);
        self.pass_memo = None;
        self.fresh_logs.clear();
        self.rows_gone = false;
        done
    }

    fn refresh_caches_with(&mut self, out: &mut Settled) -> Result<(), String> {
        let dirt = std::mem::take(&mut self.dirt);
        let moves = std::mem::take(&mut self.alias_moves);
        let writers_moved = std::mem::take(&mut self.writers_moved);
        let Some(cfg) = self.cache_config()? else {
            self.log_memo.borrow_mut().clear();
            return Ok(());
        };
        if writers_moved || moves.len() > MOVES_IN_PLACE {
            // 归回的写入者变了（按类判定的寄存器都可能变），或别名表大面积变了（盐集合变了之类）：整层重建。
            for table in TABLES {
                self.t
                    .conn()
                    .execute(&format!("DELETE FROM {table} WHERE col = ?1"), [self.col])
                    .map_err(sql)?;
            }
            return self.materialize_caches(out);
        }
        let (note, notetype, card) = (
            EntKind::Note as i64,
            EntKind::NoteType as i64,
            EntKind::Card as i64,
        );
        let mut notes: BTreeSet<Ref> = BTreeSet::new();
        let mut types: BTreeSet<Ref> = BTreeSet::new();
        let mut cards: BTreeSet<Ref> = BTreeSet::new();
        // 身份记录进出、别名挪动牵动的 ID：缓存行里按旧规范 ID / 旧定义存的东西要重看，签名比不了（签名只说「这一类的
        // 定义算出来的行没变」），这些照旧整类重算。只因寄存器（字段定义、模板……）记脏的类型才按签名判。
        let mut forced: BTreeSet<Ref> = BTreeSet::new();
        // `forced` 里确实是（或可能是）笔记类型的：重算完要写下签名。身份记录进出的 ID 按种类认（导入时这里是成千上万条
        // 笔记 / 卡，不逐个读定义）；别名挪动的最多 [MOVES_IN_PLACE] 个，逐个查。
        let mut forced_types: BTreeSet<Ref> = BTreeSet::new();
        for (kind, ent) in &dirt.entities {
            let ent = self.canon(ent)?;
            match *kind {
                k if k == note => notes.insert(ent),
                k if k == notetype => types.insert(ent),
                k if k == card => cards.insert(ent),
                _ => false,
            };
        }
        for id in &dirt.ids {
            // 身份记录进出：按现在的定义认种类（类里任何一个成员）；定义没了的，按缓存里它曾经是什么认。
            let id = self.canon(id)?;
            let mut kinds: Vec<i64> = Vec::new();
            for m in self.class_of(&id)? {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached("SELECT DISTINCT kind FROM ent_ix WHERE col = ?1 AND id = ?2")
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, m], |r| r.get(0))
                    .map_err(sql)?;
                for k in rows {
                    kinds.push(k.map_err(sql)?);
                }
            }
            notes.insert(id.clone());
            types.insert(id.clone());
            forced.insert(id.clone());
            if kinds.contains(&notetype) {
                forced_types.insert(id.clone());
            }
            if kinds.contains(&card) {
                cards.insert(id);
            }
        }
        // 别名表变了（`alias.rs` 记的：变了规范 ID 的 ID 与它前后的规范 ID）：按新表的规范 ID 重看，引用过这些 ID 的
        // 行也重看；不再是规范 ID 的那些 ID 名下的行删掉（行只按规范 ID 存）。
        let mut raw: BTreeSet<Ref> = BTreeSet::new();
        for r in &moves {
            self.moved_rows(r, &mut notes, &mut cards, &mut raw)?;
            let c = self.canon(r)?;
            notes.insert(c.clone());
            types.insert(c.clone());
            forced.insert(c.clone());
            forced_types.insert(c.clone());
            cards.insert(c);
        }
        // BUG-6153：类型签名相同只保证对同一份规范化后的笔记输入产出相同。字段别名改变会让
        // 已落库的 f/<id> 归到另一个键，模板别名改变也会影响应有卡的成员。字段 ID 本身不是
        // 笔记类型，moved_rows 也查不到藏在修改键里的引用，须强刷这些定义的所属类型。
        if !moves.is_empty() {
            for t in self.moved_definition_types(&moves, &dirt)? {
                types.insert(t.clone());
                forced.insert(t.clone());
                forced_types.insert(t);
            }
        }
        if dirt.closure {
            // 「待裁决」看删除与内容修改并不并发，答案经旧闭包：有活着的删除的笔记重看。
            let mut stmt = self
                .t
                .conn()
                .prepare_cached(
                    "SELECT DISTINCT ent FROM reg_ix WHERE col = ?1 AND ekind = ?2 AND key = ?3 AND state >= ?4",
                )
                .map_err(sql)?;
            let rows = stmt
                .query_map(params![self.col, note, key_bytes("deleted"), R_LIVE], |r| {
                    r.get::<_, Ref>(0)
                })
                .map_err(sql)?;
            for r in rows {
                notes.insert(self.canon(&r.map_err(sql)?)?);
            }
        }
        // 只有笔记部分签名变了的类型：只重算笔记行里由类型派生的列（[Index::refresh_note_keys]）。
        let mut key_types: BTreeSet<Ref> = BTreeSet::new();
        for t in &types {
            let is_forced = forced.contains(t);
            let signed = !is_forced || forced_types.contains(t);
            let sig = if signed {
                self.type_signature(t, &cfg)?
            } else {
                None
            };
            // 按签名定这一类要重算多少（[TYPE_SIG_PREFIX] 的不变式，BUG-6145）：两部分都没变 = 不重算；只有笔记部分
            // 变了 = 只重算笔记行里由类型派生的列，记下新签名。
            if let (false, Some(sig)) = (is_forced, &sig) {
                let stored = self.t.derive_cfg(self.col, &type_sig_key(t))?;
                match type_sig_change(stored.as_deref(), sig) {
                    SigChange::Same => continue,
                    SigChange::NoteKeys => {
                        self.t.set_derive_cfg(
                            self.col,
                            &type_sig_key(t),
                            Some(&stored_type_sig(sig)),
                        )?;
                        key_types.insert(t.clone());
                        continue;
                    }
                    SigChange::Cards => {}
                }
            }
            {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached("SELECT id FROM notes WHERE col = ?1 AND note_type_id = ?2")
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, t], |r| r.get::<_, Ref>(0))
                    .map_err(sql)?;
                for r in rows {
                    notes.insert(r.map_err(sql)?);
                }
            }
            // 这一类马上按现在的定义整类重算：记下现在的签名（定义不在 / 不成形的类型不记、旧的删掉）。身份记录进出的
            // 非笔记类型 ID 没有签名可记，也从来没记过。
            if signed {
                self.t.set_derive_cfg(
                    self.col,
                    &type_sig_key(t),
                    sig.as_ref().map(stored_type_sig).as_deref(),
                )?;
            }
        }
        // 这一趟整条重算的笔记（[notes]）不在这里看：整条重算写的就是同一个值。
        if !key_types.is_empty() {
            self.refresh_note_keys(&cfg, &key_types, &notes, out)?;
        }
        // 只当笔记类型看的 ID：不是笔记就从笔记集合里拿掉（没有定义、也没有缓存行的会在笔记那一步自然跳过）。
        let mut flagged: BTreeSet<Ref> = BTreeSet::new();
        for c in &dirt.card_flags {
            flagged.insert(self.canon(c)?);
        }
        if !(notes.is_empty() && cards.is_empty()) {
            for c in self.cache_pass(&cfg, notes, cards, false, out)? {
                flagged.remove(&c);
            }
        }
        if !flagged.is_empty() {
            self.in_read_pass(|ix| ix.refresh_card_flags(&cfg, &flagged, out))?;
        }
        self.cache_touched.extend(raw);
        self.cache_log_flush(false)
    }

    /// 就地升级 [InPlaceStep::DeletedPending]（BUG-5881）：缓存行标着待裁决的已删笔记按当前判据重算（与增量收尾同一趟
    /// [Index::cache_pass]，变更记录照常写，宿主按它作废）。只有这类行的推导变了：新判据对没删的笔记不变，对已删的只
    /// 可能把 1 变成 0。在调用方的写事务里；返回重算的笔记数。
    pub fn recheck_deleted_pending(&mut self) -> Result<usize, String> {
        self.writing()?;
        let Some(cfg) = self.cache_config()? else {
            return Ok(0);
        };
        let notes: BTreeSet<Ref> = {
            let mut stmt = self
                .t
                .conn()
                .prepare_cached(RECHECK_DELETED_PENDING_SQL)
                .map_err(sql)?;
            let rows = stmt
                .query_map([self.col], |r| r.get::<_, Ref>(0))
                .map_err(sql)?;
            rows.collect::<Result<_, _>>().map_err(sql)?
        };
        if notes.is_empty() {
            return Ok(0);
        }
        let n = notes.len();
        let mut out = Settled::default();
        self.cache_pass(&cfg, notes, BTreeSet::new(), false, &mut out)?;
        self.cache_log_flush(false)?;
        Ok(n)
    }

    /// 就地升级 [InPlaceStep::MistypedValues]（`CACHE_RULES` 14，BUG-6473）：以前因为值的类型不符而当作不在的，按现在的
    /// 口径重算（与增量收尾同一趟 [Index::cache_pass]）——有身份记录却没有缓存行的笔记，以及算不出视图的笔记类型的全部
    /// 笔记。身份记录真不成形的笔记也会看一遍，仍然没有行。在调用方的写事务里；返回重算的笔记数（0 = 一行没碰）。
    pub fn recheck_mistyped_values(&mut self) -> Result<usize, String> {
        self.writing()?;
        let Some(cfg) = self.cache_config()? else {
            return Ok(0);
        };
        let list =
            |ix: &Self, q: &str, args: &[&dyn rusqlite::ToSql]| -> Result<Vec<Ref>, String> {
                let mut stmt = ix.t.conn().prepare_cached(q).map_err(sql)?;
                let rows = stmt.query_map(args, |r| r.get(0)).map_err(sql)?;
                rows.collect::<Result<_, _>>().map_err(sql)
            };
        let mut notes: BTreeSet<Ref> = BTreeSet::new();
        // 缓存行按规范 ID 记：别的别名成员在这里也查不到行，归一之后再核一次。
        let rowless = format!(
            "SELECT e.id FROM ent_ix e WHERE e.col = ?1 AND e.kind = {} AND e.win = 1 \
             AND NOT EXISTS (SELECT 1 FROM notes n WHERE n.col = e.col AND n.id = e.id)",
            EntKind::Note as i64
        );
        for id in list(self, &rowless, &[&self.col])? {
            let id = self.canon(&id)?;
            let mut row = self
                .t
                .conn()
                .prepare_cached("SELECT 1 FROM notes WHERE col = ?1 AND id = ?2")
                .map_err(sql)?;
            if !row.exists(params![self.col, id]).map_err(sql)? {
                notes.insert(id);
            }
        }
        const TYPES: &str = "SELECT DISTINCT note_type_id FROM notes WHERE col = ?1";
        const OF_TYPE: &str = "SELECT id FROM notes WHERE col = ?1 AND note_type_id = ?2";
        for nt in list(self, TYPES, &[&self.col])? {
            let Some((_, _, payload)) = self.definition(&nt)? else {
                continue;
            };
            let (lines, _) = self.live_lines(EntKind::NoteType, &nt)?;
            let stored: Vec<StoredEdit<'_>> =
                lines.iter().map(|(j, s)| (j.as_str(), *s, None)).collect();
            if registers::note_type_had_mistyped_values(&payload, &stored)? {
                notes.extend(list(self, OF_TYPE, &[&self.col, &nt])?);
            }
        }
        if notes.is_empty() {
            return Ok(0);
        }
        let n = notes.len();
        let mut out = Settled::default();
        self.cache_pass(&cfg, notes, BTreeSet::new(), false, &mut out)?;
        self.cache_log_flush(false)?;
        Ok(n)
    }

    /// 就地升级 [InPlaceStep::StatOwners]（`CACHE_RULES` 12，BUG-6222）：含环或可能截短的血统连通分量
    /// （[stat_owner_suspects]）按现在的归属口径重算卡行、重放与统计行（与增量收尾同一趟 [Index::cache_pass]，按 Anki
    /// 复习时刻扩到的分量一起重算、跨组去重照常；变更记录照常写）。别的分量的统计归属走不到改了的那一支。在调用方的
    /// 写事务里；返回重算的种子卡数（0 = 一行没碰）。
    pub fn recompute_stat_owners(&mut self) -> Result<usize, String> {
        self.writing()?;
        let Some(cfg) = self.cache_config()? else {
            return Ok(0);
        };
        let cards = stat_owner_suspects(&self.history_edges()?);
        if cards.is_empty() {
            return Ok(0);
        }
        let n = cards.len();
        let mut out = Settled::default();
        self.cache_pass(&cfg, BTreeSet::new(), cards, false, &mut out)?;
        self.cache_log_flush(false)?;
        Ok(n)
    }

    /// 把这一趟记下的笔记（[Index::cache_touched]）写成一个新代号的变更记录（文件头「变更记录」）；[full] = 整层重建：
    /// 代号 + 1、下限抬到它、清空记录。没有要记的、也不是整层重建 = 什么都不写。在调用方的写事务里。
    pub(super) fn cache_log_flush(&mut self, full: bool) -> Result<(), String> {
        let touched = std::mem::take(&mut self.cache_touched);
        if !full && touched.is_empty() {
            return Ok(());
        }
        let conn = self.t.conn();
        let (gen, floor, logged): (i64, i64, i64) = conn
            .prepare_cached("SELECT gen, floor, logged FROM cache_gen WHERE col = ?1")
            .map_err(sql)?
            .query_row([self.col], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .optional()
            .map_err(sql)?
            .unwrap_or((0, 0, 0));
        let next = gen + 1;
        let (floor, logged) = if full {
            conn.prepare_cached("DELETE FROM cache_log WHERE col = ?1")
                .map_err(sql)?
                .execute([self.col])
                .map_err(sql)?;
            (next, 0)
        } else {
            let mut logged = logged;
            let mut stmt = conn
                .prepare_cached(
                    "INSERT OR IGNORE INTO cache_log (col, gen, note) VALUES (?1, ?2, ?3)",
                )
                .map_err(sql)?;
            for n in &touched {
                logged += stmt.execute(params![self.col, next, n]).map_err(sql)? as i64;
            }
            let mut floor = floor;
            if logged > LOG_KEEP {
                // 记录攒多了：从旧的一头删到剩一半，下限抬到删掉的最大代号（文件头「变更记录」）。只有对上的代号比它
                // 还旧的读者要整份重读；跟得上的读者不受影响。
                let cut: Option<i64> = conn
                    .prepare_cached(
                        "SELECT gen FROM cache_log WHERE col = ?1 ORDER BY gen DESC LIMIT 1 OFFSET ?2",
                    )
                    .map_err(sql)?
                    .query_row(params![self.col, LOG_KEEP / 2], |r| r.get(0))
                    .optional()
                    .map_err(sql)?;
                if let Some(cut) = cut {
                    let gone = conn
                        .prepare_cached("DELETE FROM cache_log WHERE col = ?1 AND gen <= ?2")
                        .map_err(sql)?
                        .execute(params![self.col, cut])
                        .map_err(sql)?;
                    logged -= gone as i64;
                    floor = floor.max(cut);
                }
            }
            (floor, logged)
        };
        conn.prepare_cached(
            "INSERT OR REPLACE INTO cache_gen (col, gen, floor, logged) VALUES (?1, ?2, ?3, ?4)",
        )
        .map_err(sql)?
        .execute(params![self.col, next, floor, logged])
        .map_err(sql)?;
        Ok(())
    }

    // ------------------------------------------------------------ 读索引

    /// 一个实体（规范 ID）的定义：(种类, 操作主键, 身份记录的数据，嵌的 ID 已归一)。类里不止一个成员有定义时取归一后
    /// 规范 JSON 文本最小的、再取操作号最小的（[Index] 选一个 ID 的定义的同一个规则搬到类上，与到达顺序无关）。
    pub(super) fn definition(&self, id: &Ref) -> Result<Option<(i64, i64, Value)>, String> {
        let canon = self.canon(id)?;
        let mut best: Option<((String, crate::sync2::vv::OpId), (i64, i64, Value))> = None;
        for m in self.class_of(&canon)? {
            let row: Option<(i64, i64)> = {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT kind, k FROM ent_ix WHERE col = ?1 AND id = ?2 AND win = 1",
                    )
                    .map_err(sql)?;
                let mut rows = stmt.query(params![self.col, m]).map_err(sql)?;
                match rows.next().map_err(sql)? {
                    Some(r) => Some((r.get(0).map_err(sql)?, r.get(1).map_err(sql)?)),
                    None => None,
                }
            };
            let Some((kind, k)) = row else { continue };
            let e = self
                .t
                .entry_by_key(k)?
                .ok_or_else(|| format!("gen4 cache: entity row {k} has no op"))?;
            if let Some(Body4::Entity { kind: ek, data, .. }) = body_of(&e) {
                // 协议 3 `project_entity` 存的就是这份数据的规范 JSON。
                let d: Value = serde_json::from_str(&data).unwrap_or(Value::Null);
                let d = self.canonical_json(&d)?;
                let rec = json!({"id": canon.text(), "p": "", "k": ek.wire(), "d": d}).to_string();
                let rank = (rec, e.id);
                if best.as_ref().is_none_or(|(b, _)| rank < *b) {
                    best = Some((rank, (kind, k, d)));
                }
            }
        }
        Ok(best.map(|(_, d)| d))
    }

    /// 一个实体（规范 ID）按类判定活着的修改行（寄存器内核的输入，规范形）与其中最大的 HLC 物理时刻（没有 = 0）：
    /// `class.rs` [Index::class_lines]（文件头「别名」第 2、3 条）。
    fn live_lines(
        &mut self,
        kind: EntKind,
        id: &Ref,
    ) -> Result<(Vec<(String, Option<i64>)>, i64), String> {
        self.class_lines(kind, id)
    }

    /// 一条笔记（规范 ID [n]）的视图摘要（`caches::NoteInfo`：笔记类型、字段、标签、牌组、删除、出处……）：身份记录
    /// 的胜者 + 按类判定活着的修改 + 类里各成员的标签并起来判。返回 (身份记录的操作主键, 活着的修改里最大的 HLC 物理
    /// 时刻, 摘要)。笔记行的物化与读命令（`cmd/columns.rs` 的 `anki_notes_info`）共用这一份。
    ///
    /// 不是笔记（只是种类未定的 ID）、身份记录没了、或身份记录不成形（缺 `noteTypeId`、字段类型不对）= None：真相里的
    /// 操作来自别的设备，一条坏操作不能让整个索引层的收尾失败。协议 3 在这里让整次刷新失败（文件头「与协议 3 的差别」）。
    pub(super) fn note_info(&mut self, n: &Ref) -> Result<Option<(i64, i64, NoteInfo)>, String> {
        let def = self
            .definition(n)?
            .filter(|(kind, ..)| *kind == EntKind::Note as i64);
        let Some((_, def_k, payload)) = def else {
            return Ok(None);
        };
        let (lines, edited) = self.live_lines(EntKind::Note, n)?;
        let stored: Vec<StoredEdit<'_>> =
            lines.iter().map(|(j, s)| (j.as_str(), *s, None)).collect();
        let Ok(mut view) = registers::note_view_of(&payload, &stored) else {
            return Ok(None);
        };
        // 协议 3 把 OR-Set 的结果写成一条合成的 `tags` 修改行再交给视图；这里直接给结果，同一个值。类里各成员的
        // 标签操作并起来判（文件头「别名」第 4 条）。
        view["t"] = json!(self.class_tags(n)?);
        Ok(Some((def_k, edited, NoteInfo::of(&n.text(), &view))))
    }

    /// 一条笔记（规范 ID）没被清除的标签操作里最大的 HLC 物理时刻（没有 = 0）。
    pub(super) fn tag_time(&self, note: &Ref) -> Result<i64, String> {
        let mut top = 0;
        for m in self.class_of(note)? {
            let ks: Vec<i64> = {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT DISTINCT k FROM tag_ix WHERE col = ?1 AND note = ?2 AND state >= 0",
                    )
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, m], |r| r.get(0))
                    .map_err(sql)?;
                rows.collect::<Result<_, _>>().map_err(sql)?
            };
            for k in ks {
                if let Some(h) = self.t.head_by_key(k)? {
                    top = top.max(h.wall);
                }
            }
        }
        Ok(top)
    }

    /// 一张卡（规范 ID）的日志：每个规范日志 ID 一条，按代表的 (发生时刻, 操作主键)。代表是这个规范日志 ID 的全部
    /// 份（类里每个原值日志 ID 落在任何卡上的每一条）里操作号最小的那条（`log_ix.win` 的规则搬到类上，设计 §5.3
    /// `logs_of_class`）；代表落在这张卡的类里，这条日志才算这张卡的。规范日志 ID 只有一个成员时就是 `win = 1` 那条。
    pub(super) fn card_logs(&self, card: &Ref) -> Result<Vec<LogIn>, String> {
        self.card_log_keys(card)?
            .into_iter()
            .map(|k| self.log_at(k))
            .collect()
    }

    /// [Index::card_logs] 那些日志的操作主键，同一个顺序。
    pub(super) fn card_log_keys(&self, card: &Ref) -> Result<Vec<i64>, String> {
        let mut reps: BTreeMap<Ref, (i64, i64)> = BTreeMap::new();
        let class = self.class_of(card)?;
        for m in &class {
            // 每条日志的规范日志 ID（[Index::canonical] 的同一张表：表里没有 = 它自己）与它的别名类里有没有别的成员
            // （[Index::members] 的同一个条件 `canon != id`，走 `alias_canon`），与日志行同一条语句带出来：不再每条日志
            // 各查三四次别名表（一张复习过几十次的卡就是上百次点查，BUG-5572）。
            let rows: Vec<(i64, i64, Ref, bool)> = {
                let mut stmt = self.t.conn().prepare_cached(CARD_LOGS_SQL).map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, m], |r| {
                        Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
                    })
                    .map_err(sql)?;
                rows.collect::<Result<_, _>>().map_err(sql)?
            };
            for (k, at, canon, aliased) in rows {
                if reps.contains_key(&canon) {
                    continue;
                }
                let pick = if aliased {
                    self.log_rep(&canon, &class)?
                } else {
                    Some((at, k))
                };
                if let Some(p) = pick {
                    reps.insert(canon, p);
                }
            }
        }
        let mut order: Vec<(i64, i64)> = reps.into_values().collect();
        order.sort_unstable();
        Ok(order.into_iter().map(|(_, k)| k).collect())
    }

    /// 规范日志 ID [canon] 的代表：全部份里操作号最小的；它落在 [cards] 里才返回 (发生时刻, 操作主键)。
    fn log_rep(&self, canon: &Ref, cards: &[Ref]) -> Result<Option<(i64, i64)>, String> {
        Ok(self
            .log_class_rep(canon)?
            .filter(|(_, _, card)| cards.contains(card))
            .map(|(k, at, _)| (at, k)))
    }

    /// 规范日志 ID [canon]（必须已是规范 ID）的别名类（它自己与出现过的成员，[Index::class_of]）的代表：类里每个成员的
    /// `win = 1` 行（每个原值日志 ID 操作号最小的那份）中操作号最小的那条，(操作主键, 发生时刻, 落在哪张卡上（原值）)；
    /// 类里一条日志都没有 = None。全类的行一条语句取齐（[LOG_REP_SQL]），不先列成员再逐个查（迁移来的库里每条日志都
    /// 带一条旧 ID 的别名，逐个查是每条日志四五次点查，BUG-5572）。
    /// 「按类取代表」只有这一份：缓存层的 [Index::card_logs]、`cmd/training.rs` 的 RWKV 尾巴都调它。
    pub(crate) fn log_class_rep(&self, canon: &Ref) -> Result<Option<(i64, i64, Ref)>, String> {
        let mut best: Option<(crate::sync2::vv::OpId, i64, i64, Ref)> = None;
        let mut stmt = self.t.conn().prepare_cached(LOG_REP_SQL).map_err(sql)?;
        let rows: Vec<(i64, i64, Ref)> = stmt
            .query_map(params![self.col, canon], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?))
            })
            .map_err(sql)?
            .collect::<Result<_, _>>()
            .map_err(sql)?;
        for (k, at, card) in rows {
            let op = self.t.id_of_key(k)?;
            if best.as_ref().is_none_or(|b| op < b.0) {
                best = Some((op, k, at, card));
            }
        }
        Ok(best.map(|(_, k, at, card)| (k, at, card)))
    }

    /// 这个集合是不是重建出来的（`cmd/collection_rebuild.rs`）。只有那里的日志带得了 [LogSource]。
    pub(super) fn rebuilt(&self) -> Result<bool, String> {
        if let Some(v) = self.rebuilt.get() {
            return Ok(*v);
        }
        let b = self.t.binding(self.col)?;
        let v = b.is_some_and(|b| super::cmd::collection_rebuild::is_rebuilt_dir(&b.dir));
        Ok(*self.rebuilt.get_or_init(|| v))
    }

    /// 一条日志操作的投影行（协议 3 `log_row` 同一份拼法）。
    pub(super) fn log_at(&self, k: i64) -> Result<LogIn, String> {
        let src = self.log_src(k)?;
        log_in(k, &src, &|s| self.canonical_text(s), &|s| {
            self.canonical_key(s)
        })
    }

    /// 解出来的一条日志 → [LogSrc]：重建出来的集合（[Index::rebuilt]）里先把抄来的来历还原到字段上（[LogSource::take]）。
    /// 造 [LogSrc] 只走这里：投影行与训练集直读（`training_logs.rs`）看到的是同一份。
    pub(super) fn log_src_of(
        &self,
        mut log: Log4,
        wall: i64,
        logical: u32,
        device: Id,
    ) -> Result<LogSrc, String> {
        let source = if self.rebuilt()? {
            LogSource::take(&mut log, wall)
        } else {
            LogSource::default()
        };
        Ok(LogSrc {
            log,
            wall,
            logical,
            device,
            source,
        })
    }

    /// 日志操作 [k] 解出来的内容。这一趟里解过的（[Index::log_memo]）不再读回来解一遍。
    pub(super) fn log_src(&self, k: i64) -> Result<Arc<LogSrc>, String> {
        if let Some(s) = self.log_memo.borrow().get(&k) {
            return Ok(Arc::clone(s));
        }
        if let Some(LogRead {
            log,
            wall,
            logical,
            device,
        }) = self.t.log_read(k)?
        {
            return Ok(Arc::new(self.log_src_of(log, wall, logical, device)?));
        }
        let e = self
            .t
            .entry_by_key(k)?
            .ok_or_else(|| format!("gen4 cache: log row {k} has no op"))?;
        let (wall, logical) = match &e.body {
            SlotBody::Op(op) => (op.hlc.wall, op.hlc.logical),
            SlotBody::Raw3(raw) => {
                let h = raw.hlc();
                (h.wall, h.logical)
            }
            _ => return Err(format!("gen4 cache: log row {k} is not an op")),
        };
        let Some(Body4::Log(log)) = body_of(&e) else {
            return Err(format!("gen4 cache: log row {k} is not a log"));
        };
        Ok(Arc::new(self.log_src_of(
            log,
            wall,
            logical,
            e.id.device,
        )?))
    }

    /// 日志 [k] 拼投影行要的全部输入，归一要查的别名先查好：之后的拼行、重放不碰库（[lineage_of]）。`extra` / `res` 里可能
    /// 嵌着别的 ID 的少数几条当场拼好。[canon]：同一张卡的日志共用的归一结果。
    fn log_job(&self, k: i64, canon: &mut HashMap<[u8; 16], Ref>) -> Result<LogJob, String> {
        let src = self.log_src(k)?;
        let l = &src.log;
        if may_embed_id(&l.extra) || l.res.as_deref().is_some_and(may_embed_id) {
            return Ok(LogJob::Done(self.log_at(k)?));
        }
        let mut ids: Vec<([u8; 16], Ref)> = Vec::with_capacity(4);
        for key in [
            Some(&l.id),
            Some(&l.card),
            l.note.as_ref(),
            l.revokes.as_ref(),
        ]
        .into_iter()
        .flatten()
        {
            let Ref::Uuid(b) = Ref::of(key) else { continue };
            let to = match canon.get(&b) {
                Some(c) => c.clone(),
                None => {
                    let c = self.canonical_embedded(&Id(b))?;
                    canon.insert(b, c.clone());
                    c
                }
            };
            ids.push((b, to));
        }
        Ok(LogJob::Raw { k, src, ids })
    }

    // ------------------------------------------------------------ 链接

    /// 一张卡的后继与前身（`historyFrom/` 键、不看值；活着的修改）。
    fn load_links(&self, links: &mut Links, card: &Ref) -> Result<(), String> {
        if links.succ.contains_key(card) {
            return Ok(());
        }
        let mut succ: BTreeSet<Ref> = BTreeSet::new();
        let mut pred: BTreeSet<Ref> = BTreeSet::new();
        for m in self.class_of(card)? {
            {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT DISTINCT ent FROM reg_ix WHERE col = ?1 AND ekind = 4 AND key = ?2 AND state >= ?3",
                    )
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(
                        params![
                            self.col,
                            key_bytes(&format!("historyFrom/{}", m.text())),
                            R_LIVE
                        ],
                        |r| r.get::<_, Ref>(0),
                    )
                    .map_err(sql)?;
                for r in rows {
                    succ.insert(self.canon(&r.map_err(sql)?)?);
                }
            }
            let mut stmt = self
                .t
                .conn()
                .prepare_cached(
                    "SELECT DISTINCT key FROM reg_ix WHERE col = ?1 AND ekind = 4 AND ent = ?2 AND state >= ?3",
                )
                .map_err(sql)?;
            let rows = stmt
                .query_map(params![self.col, m, R_LIVE], |r| r.get::<_, Vec<u8>>(0))
                .map_err(sql)?;
            for r in rows {
                if let Some(p) = history_from(&r.map_err(sql)?)? {
                    pred.insert(ref_of(&self.canon_text(&p)?));
                }
            }
        }
        links.succ.insert(card.clone(), succ.into_iter().collect());
        links.pred.insert(card.clone(), pred.into_iter().collect());
        Ok(())
    }

    /// [seeds] 所在的连通分量之并。
    fn link_family(
        &self,
        links: &mut Links,
        seeds: &BTreeSet<Ref>,
    ) -> Result<BTreeSet<Ref>, String> {
        self.link_closure(links, seeds, Way::Both)
    }

    /// 从 [seeds] 沿 [way] 走到底的全部卡，含 [seeds]。
    fn link_closure(
        &self,
        links: &mut Links,
        seeds: &BTreeSet<Ref>,
        way: Way,
    ) -> Result<BTreeSet<Ref>, String> {
        let mut family = seeds.clone();
        let mut frontier: Vec<Ref> = seeds.iter().cloned().collect();
        while let Some(c) = frontier.pop() {
            self.load_links(links, &c)?;
            let succ = links.succ[&c].iter().filter(|_| way != Way::Pred);
            let pred = links.pred[&c].iter().filter(|_| way != Way::Succ);
            for n in succ.chain(pred) {
                if family.insert(n.clone()) {
                    frontier.push(n.clone());
                }
            }
        }
        Ok(family)
    }

    /// [cards] 上 Anki 导入复习的发生时刻在这个集合里出现过的全部卡（协议 3 `anki_partners` 同口径：只按时刻粗筛，
    /// 是不是同一事件由去重判）。
    fn anki_partners(&self, cards: &BTreeSet<Ref>) -> Result<BTreeSet<Ref>, String> {
        let mut times: BTreeSet<i64> = BTreeSet::new();
        for c in cards {
            for m in self.class_of(c)? {
                let ks: Vec<i64> = {
                    let mut stmt = self
                        .t
                        .conn()
                        .prepare_cached(
                            "SELECT k FROM log_ix WHERE col = ?1 AND card = ?2 AND win = 1",
                        )
                        .map_err(sql)?;
                    let rows = stmt
                        .query_map(params![self.col, m], |r| r.get(0))
                        .map_err(sql)?;
                    rows.collect::<Result<_, _>>().map_err(sql)?
                };
                for k in ks {
                    let s = self.log_noted(k)?;
                    if is_anki_review(&s.log) {
                        times.insert(s.log.at);
                    }
                }
            }
        }
        // 同刻的日志多半就是 [cards] 自己的：它们的伙伴已经在里面了，只看落在别的卡上的。先只读索引 `log_at`（卡是主键的
        // 一列、索引自带），不为每一刻回表、解一遍操作。
        let mut out = BTreeSet::new();
        let mut same = self
            .t
            .conn()
            .prepare_cached("SELECT card, k FROM log_ix WHERE col = ?1 AND at = ?2")
            .map_err(sql)?;
        for at in times {
            let rows: Vec<(Ref, i64)> = same
                .query_map(params![self.col, at], |r| Ok((r.get(0)?, r.get(1)?)))
                .map_err(sql)?
                .collect::<Result<_, _>>()
                .map_err(sql)?;
            for (raw, k) in rows {
                let card = self.canon(&raw)?;
                if cards.contains(&card) || out.contains(&card) {
                    continue;
                }
                let win: i64 = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT win FROM log_ix WHERE col = ?1 AND card = ?2 AND at = ?3 AND k = ?4",
                    )
                    .map_err(sql)?
                    .query_row(params![self.col, raw, at, k], |r| r.get(0))
                    .map_err(sql)?;
                if win == 1 && is_anki_review(&self.log_noted(k)?.log) {
                    out.insert(card);
                }
            }
        }
        Ok(out)
    }

    /// 日志操作 [k] 的内容，解过的记进 [Index::log_memo]：找同刻复习的卡时每条日志要看两遍，拼投影行再看一遍。
    fn log_noted(&self, k: i64) -> Result<Arc<LogSrc>, String> {
        let s = self.log_src(k)?;
        self.log_memo.borrow_mut().insert(k, Arc::clone(&s));
        Ok(s)
    }

    /// 全库的「后继 → 前身」链接（规范卡 ID；`historyFrom/` 键、不看值，活着的修改）：[Index::all_components] 与
    /// 就地升级 [InPlaceStep::StatOwners] 共用。
    fn history_edges(&self) -> Result<Vec<(Ref, Ref)>, String> {
        let mut edges: Vec<(Ref, Ref)> = Vec::new();
        let mut stmt = self
            .t
            .conn()
            .prepare_cached(
                "SELECT ent, key FROM reg_ix WHERE col = ?1 AND ekind = 4 AND state >= ?2",
            )
            .map_err(sql)?;
        let mut rows = stmt.query(params![self.col, R_LIVE]).map_err(sql)?;
        while let Some(r) = rows.next().map_err(sql)? {
            let ent: Ref = r.get(0).map_err(sql)?;
            let key = match r.get_ref(1).map_err(sql)? {
                ValueRef::Blob(b) => b.to_vec(),
                _ => return Err("gen4 cache: bad register key".to_owned()),
            };
            if let Some(p) = history_from(&key)? {
                edges.push((self.canon(&ent)?, ref_of(&self.canon_text(&p)?)));
            }
        }
        Ok(edges)
    }

    /// 全集合的卡按链接分成连通分量（全量重建）：笔记应有的卡、有日志的卡、链接的两端。
    fn all_components(&self, plans: &HashMap<Ref, Plan>) -> Result<Vec<Vec<Ref>>, String> {
        let mut nodes: BTreeSet<Ref> = plans.keys().cloned().collect();
        {
            let mut stmt = self
                .t
                .conn()
                .prepare_cached("SELECT DISTINCT card FROM log_ix WHERE col = ?1")
                .map_err(sql)?;
            let rows = stmt
                .query_map([self.col], |r| r.get::<_, Ref>(0))
                .map_err(sql)?;
            for r in rows {
                nodes.insert(self.canon(&r.map_err(sql)?)?);
            }
        }
        let edges = self.history_edges()?;
        for (a, b) in &edges {
            nodes.insert(a.clone());
            nodes.insert(b.clone());
        }
        let index: HashMap<&Ref, usize> = nodes.iter().enumerate().map(|(i, n)| (n, i)).collect();
        let mut parent: Vec<usize> = (0..nodes.len()).collect();
        fn find(parent: &mut [usize], mut x: usize) -> usize {
            while parent[x] != x {
                parent[x] = parent[parent[x]];
                x = parent[x];
            }
            x
        }
        for (a, b) in &edges {
            let (ra, rb) = (find(&mut parent, index[a]), find(&mut parent, index[b]));
            if ra != rb {
                parent[ra.max(rb)] = ra.min(rb);
            }
        }
        let mut comps: BTreeMap<usize, Vec<Ref>> = BTreeMap::new();
        for (i, n) in nodes.iter().enumerate() {
            let r = find(&mut parent, i);
            comps.entry(r).or_default().push(n.clone());
        }
        Ok(comps.into_values().collect())
    }

    /// 上一次物化时与 [cards] 在同一个归属关系里的卡：这些卡的日志现在归谁、这些卡名下的统计行是谁的日志。链接被撤掉
    /// 后旧分量裂开，裂出去的那半不在新的连通分量里，但它的日志原来记在这边的卡名下——不一起重算就会丢行。统计行按
    /// 规范日志 ID 存、日志索引按原值存，两边经别名类对上。
    fn old_partners(&self, cards: &BTreeSet<Ref>) -> Result<BTreeSet<Ref>, String> {
        let mut out = BTreeSet::new();
        for c in cards {
            // 这张卡名下的统计行的日志，现在落在哪些卡上。
            let logs: Vec<Ref> = {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached("SELECT log FROM stats WHERE col = ?1 AND card = ?2")
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, c], |r| r.get::<_, Ref>(0))
                    .map_err(sql)?;
                rows.collect::<Result<_, _>>().map_err(sql)?
            };
            for log in logs {
                for id in self.class_of(&log)? {
                    let mut stmt = self
                        .t
                        .conn()
                        .prepare_cached(
                            "SELECT DISTINCT card FROM log_ix WHERE col = ?1 AND id = ?2",
                        )
                        .map_err(sql)?;
                    let rows = stmt
                        .query_map(params![self.col, id], |r| r.get::<_, Ref>(0))
                        .map_err(sql)?;
                    for r in rows {
                        out.insert(self.canon(&r.map_err(sql)?)?);
                    }
                }
            }
            // 这张卡（类里每个成员）上的日志，统计行记在谁名下。
            for m in self.class_of(c)? {
                let copies: Vec<(Ref, i64)> = {
                    let mut stmt = self
                        .t
                        .conn()
                        .prepare_cached(
                            "SELECT DISTINCT id, at FROM log_ix WHERE col = ?1 AND card = ?2",
                        )
                        .map_err(sql)?;
                    let rows = stmt
                        .query_map(params![self.col, m], |r| Ok((r.get(0)?, r.get(1)?)))
                        .map_err(sql)?;
                    rows.collect::<Result<_, _>>().map_err(sql)?
                };
                for (id, at) in copies {
                    // 统计行的发生时刻就是日志的发生时刻：按主键 (col, at, log) 点读。
                    let log = self.canon(&id)?;
                    // 上一次物化之后才有的日志（没有别的写法）没有统计行。
                    if log == id
                        && self.fresh_logs.contains(&id)
                        && self.aliases_of(&id)?.is_empty()
                    {
                        continue;
                    }
                    for owner in self.stat_owners(at, &log)? {
                        out.insert(owner);
                    }
                }
            }
        }
        Ok(out)
    }

    /// 规范日志 [log]（发生在 [at]）的统计行记在谁名下。
    fn stat_owners(&self, at: i64, log: &Ref) -> Result<Vec<Ref>, String> {
        let mut stmt = self
            .t
            .conn()
            .prepare_cached("SELECT card FROM stats WHERE col = ?1 AND at = ?2 AND log = ?3")
            .map_err(sql)?;
        let rows = stmt
            .query_map(params![self.col, at, log], |r| r.get::<_, Ref>(0))
            .map_err(sql)?;
        rows.collect::<Result<_, _>>().map_err(sql)
    }

    /// 只过一遍笔记类型的寄存器分区（主键前缀 col, ekind），不按每个变动 ID 扫笔记。
    /// moves 包含原值和新旧规范值。变动可由别的写入间接引起，不能只看本批改过的定义；
    /// 反过来，本批拿走的最后一条写入可能已经不在 reg_ix 里了，由 Dirt 补齐。
    fn moved_definition_types(
        &self,
        moves: &BTreeSet<Ref>,
        dirt: &Dirt,
    ) -> Result<BTreeSet<Ref>, String> {
        let mut keys = HashSet::new();
        for id in moves {
            let text = id.text();
            keys.insert(key_bytes(&format!("fieldDef/{text}")));
            keys.insert(key_bytes(&format!("tmplDef/{text}")));
        }
        let mut owners = BTreeSet::new();
        for (ent, key) in &dirt.definitions {
            if keys.contains(key) {
                owners.insert(self.canon(ent)?);
            }
        }
        let mut stmt = self
            .t
            .conn()
            .prepare_cached("SELECT DISTINCT ent, key FROM reg_ix WHERE col = ?1 AND ekind = ?2")
            .map_err(sql)?;
        let mut rows = stmt
            .query(params![self.col, EntKind::NoteType as i64])
            .map_err(sql)?;
        while let Some(r) = rows.next().map_err(sql)? {
            let key = r
                .get_ref(1)
                .map_err(sql)?
                .as_blob()
                .map_err(|e| e.to_string())?;
            if keys.contains(key) {
                owners.insert(self.canon(&r.get(0).map_err(sql)?)?);
            }
        }
        Ok(owners)
    }

    /// 别名表里变了的一个 ID [r]（`alias.rs` 记的）牵动的缓存行：引用它的笔记行（ID、笔记类型、牌组）与卡行（ID、
    /// 笔记、模板、牌组）所属的笔记进 [notes]；它名下的统计行的归属卡、它当日志时落在的卡（卡行的最后一条日志随卡重算）
    /// 进 [cards]。它已不是规范 ID 时，它名下的笔记行、卡行、统计行删掉（行只按规范 ID 存，重算按新的规范 ID 写回）。
    /// 每一问都是按键查（`notes_deck` / `cards_deck` / `cards_template` 三个索引就是为它建的）。
    fn moved_rows(
        &self,
        r: &Ref,
        notes: &mut BTreeSet<Ref>,
        cards: &mut BTreeSet<Ref>,
        raw: &mut BTreeSet<Ref>,
    ) -> Result<(), String> {
        let conn = self.t.conn();
        let refs = |q: &str| -> Result<Vec<Ref>, String> {
            let mut stmt = conn.prepare_cached(q).map_err(sql)?;
            let rows = stmt
                .query_map(params![self.col, r], |x| x.get::<_, Ref>(0))
                .map_err(sql)?;
            rows.collect::<Result<_, _>>().map_err(sql)
        };
        for q in [
            "SELECT id FROM notes WHERE col = ?1 AND id = ?2",
            "SELECT id FROM notes WHERE col = ?1 AND note_type_id = ?2",
            "SELECT id FROM notes WHERE col = ?1 AND deck_id = ?2",
            "SELECT note_id FROM cards WHERE col = ?1 AND id = ?2",
            "SELECT note_id FROM cards WHERE col = ?1 AND note_id = ?2",
            "SELECT note_id FROM cards WHERE col = ?1 AND template_id = ?2",
            "SELECT note_id FROM cards WHERE col = ?1 AND deck_id = ?2",
        ] {
            for n in refs(q)? {
                notes.insert(self.canon(&n)?);
                raw.insert(n);
            }
        }
        for c in refs("SELECT DISTINCT card FROM stats WHERE col = ?1 AND card = ?2")? {
            cards.insert(self.canon(&c)?);
        }
        let copies: Vec<(Ref, i64)> = {
            let mut stmt = conn
                .prepare_cached("SELECT card, at FROM log_ix WHERE col = ?1 AND id = ?2")
                .map_err(sql)?;
            let rows = stmt
                .query_map(params![self.col, r], |x| Ok((x.get(0)?, x.get(1)?)))
                .map_err(sql)?;
            rows.collect::<Result<_, _>>().map_err(sql)?
        };
        let gone = self.canon(r)? != *r;
        for (card, at) in &copies {
            cards.insert(self.canon(card)?);
            for owner in self.stat_owners(*at, r)? {
                cards.insert(self.canon(&owner)?);
            }
            if gone {
                conn.prepare_cached("DELETE FROM stats WHERE col = ?1 AND at = ?2 AND log = ?3")
                    .map_err(sql)?
                    .execute(params![self.col, at, r])
                    .map_err(sql)?;
            }
        }
        if gone {
            raw.insert(r.clone());
            self.delete_note_rows(r)?;
            for q in [
                "DELETE FROM cards WHERE col = ?1 AND id = ?2",
                "DELETE FROM stats WHERE col = ?1 AND card = ?2",
            ] {
                conn.prepare_cached(q)
                    .map_err(sql)?
                    .execute(params![self.col, r])
                    .map_err(sql)?;
            }
        }
        Ok(())
    }

    /// 一批碰到的卡扩成连通分量，再按 Anki 复习时刻与旧的归属关系扩到不动点；按分量返回。
    fn dirty_components(&self, cards: &BTreeSet<Ref>) -> Result<Vec<Vec<Ref>>, String> {
        let mut links = Links::default();
        let mut family = self.link_family(&mut links, cards)?;
        loop {
            let mut partners = self.anki_partners(&family)?;
            partners.extend(self.old_partners(&family)?);
            if partners.iter().all(|p| family.contains(p)) {
                break;
            }
            let grown: BTreeSet<Ref> = family.union(&partners).cloned().collect();
            family = self.link_family(&mut links, &grown)?;
        }
        let mut comps: Vec<Vec<Ref>> = Vec::new();
        let mut done: HashSet<Ref> = HashSet::new();
        for c in &family {
            if done.contains(c) {
                continue;
            }
            let comp = self.link_family(&mut links, &BTreeSet::from([c.clone()]))?;
            done.extend(comp.iter().cloned());
            comps.push(comp.into_iter().collect());
        }
        Ok(comps)
    }

    // ------------------------------------------------------------ 物化

    /// 就地升级 [InPlaceStep::WordField]（`CACHE_RULES` 9，BUG-5943）：有单词字段或读音字段的类型（别的类型两列恒空，
    /// 跳过不读）的笔记按现在的口径只重算笔记行里由类型派生的列（[Index::refresh_note_keys]，与整份物化同一个函数），
    /// 只写变了的行，记进这一趟的变更记录。不碰卡行、不重放。返回改了的行数；还没有缓存配置 = 0（随后的整份物化按新
    /// 口径建）。
    pub(super) fn refresh_term_keys(&mut self) -> Result<usize, String> {
        self.writing()?;
        let Some(cfg) = self.cache_config()? else {
            return Ok(0);
        };
        let ids: Vec<Ref> = {
            let mut stmt = self
                .t
                .conn()
                .prepare("SELECT DISTINCT note_type_id FROM notes WHERE col = ?1")
                .map_err(sql)?;
            let rows = stmt.query_map([self.col], |r| r.get(0)).map_err(sql)?;
            rows.collect::<Result<_, _>>().map_err(sql)?
        };
        let mut types: BTreeSet<Ref> = BTreeSet::new();
        for nt in ids {
            if self
                .type_info(&nt, &cfg)?
                .is_some_and(|t| t.has_term_keys())
            {
                types.insert(nt);
            }
        }
        let changed =
            self.refresh_note_keys(&cfg, &types, &BTreeSet::new(), &mut Settled::default())?;
        if changed > 0 {
            self.cache_log_flush(false)?;
        }
        Ok(changed)
    }

    /// 只重算 [types]（笔记行里记的笔记类型 ID）这几类笔记的笔记行里由类型派生的列（`caches::NoteKeys`：`term_key` /
    /// `reading_key` / `sort_field` / `dupe_norm`，与整份物化同一个函数 `caches::note_keys`），只写变了的行、只把它们
    /// 记进这一趟的变更记录（[Index::cache_touched]，调用方 flush）；[skip] 里的笔记不看（这一趟整条重算）。不碰卡行、
    /// 不重放、不重算统计，笔记行别的列（含 `updated_at`：只看笔记自己的操作与标签）不动。返回改了的行数，同时计进
    /// [Settled::cache_notes]。
    ///
    /// 两处用：笔记类型只改了笔记部分签名（[Index::refresh_caches]，例如改排序字段、给按名字认出的单词字段改名、调序
    /// 换了首字段：整类重算要逐条重放卡、重写统计，两万多条笔记要半分钟，BUG-6145）、就地升级
    /// [InPlaceStep::WordField]。
    pub(super) fn refresh_note_keys(
        &mut self,
        cfg: &CacheConfig,
        types: &BTreeSet<Ref>,
        skip: &BTreeSet<Ref>,
        out: &mut Settled,
    ) -> Result<usize, String> {
        // 这一趟只写笔记行的这几列，别名表、写入者表、内置规则表都不变：同读命令的一趟按类读（[Index::in_read_pass]），
        // 写入者表与规则表各读一次、别名表的查询记住——每条笔记几十个字段键都要归一，键里的字段 ID 在一个类型里就那几十个。
        let changed = self.in_read_pass(|ix| ix.refresh_note_keys_with(cfg, types, skip))?;
        out.cache_notes += changed as u64;
        Ok(changed)
    }

    fn refresh_note_keys_with(
        &mut self,
        cfg: &CacheConfig,
        types: &BTreeSet<Ref>,
        skip: &BTreeSet<Ref>,
    ) -> Result<usize, String> {
        let mut changed = 0;
        for nt in types {
            let Some(ti) = self.type_info(nt, cfg)? else {
                continue;
            };
            // 只读 [caches::note_keys] 要的那几个字段寄存器（`f/<字段 ID>`）：一个类型几十个字段时，按类拼全部字段的行、
            // 物化整条笔记占了这条路径的大头。原值键只按「是字段键」粗筛：键里的字段 ID 归到哪个规范 ID 除了别名表还有
            // 内置实体的规则（带盐的内置字段从不作为实体出现，`class.rs` `canonical_embedded`），按规范键定夺才对得上
            // （字段 ID 已是规范 ID）。
            let want: HashSet<String> = ti
                .note_key_fields()
                .into_iter()
                .map(|f| format!("f/{f}"))
                .collect();
            let pre = |k: &str| k.starts_with("f/");
            let tracks = |k: &str| want.contains(k);
            let rows: Vec<(Ref, caches::NoteKeys)> = {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT id, term_key, reading_key, sort_field, dupe_norm FROM notes \
                         WHERE col = ?1 AND note_type_id = ?2",
                    )
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, nt], |r| {
                        Ok((
                            r.get(0)?,
                            caches::NoteKeys {
                                term: r.get(1)?,
                                reading: r.get(2)?,
                                sort: r.get(3)?,
                                dupe: r.get(4)?,
                            },
                        ))
                    })
                    .map_err(sql)?;
                rows.collect::<Result<_, _>>().map_err(sql)?
            };
            for (n, old) in rows {
                if skip.contains(&n) {
                    continue;
                }
                // 身份记录没了 / 不成形的笔记上一次收尾已经删了它的行（这一批才变的在 [skip] 里），这里不读身份记录。
                let lines = self.class_lines_picked(EntKind::Note, &n, &pre, &tracks, "")?;
                let stored: Vec<StoredEdit<'_>> = lines
                    .iter()
                    .map(|(_, j, s)| (j.as_str(), *s, None))
                    .collect();
                let fields = registers::note_fields_of(&stored)?;
                let keys = caches::note_keys(&fields, Some(&ti));
                if keys == old {
                    continue;
                }
                self.t
                    .conn()
                    .prepare_cached(
                        "UPDATE notes SET term_key = ?3, reading_key = ?4, sort_field = ?5, dupe_norm = ?6 \
                         WHERE col = ?1 AND id = ?2",
                    )
                    .map_err(sql)?
                    .execute(params![
                        self.col,
                        n,
                        keys.term,
                        keys.reading,
                        keys.sort,
                        keys.dupe
                    ])
                    .map_err(sql)?;
                self.cache_touched.insert(n);
                changed += 1;
            }
        }
        Ok(changed)
    }

    /// 笔记类型 [id]（规范 ID）此刻的缓存签名（记进 [TYPE_SIG_PREFIX] 的是 [stored_type_sig]）：定义不在、不是笔记类型、不成形 = None。
    fn type_signature(
        &mut self,
        id: &Ref,
        cfg: &CacheConfig,
    ) -> Result<Option<CacheSignature>, String> {
        if !matches!(self.definition(id)?, Some((kind, _, _)) if kind == EntKind::NoteType as i64) {
            return Ok(None);
        }
        Ok(self.type_info(id, cfg)?.map(|ti| ti.cache_signature()))
    }

    /// 就地升级 [InPlaceStep::TypeSignatures]（BUG-6145）：按此刻的笔记类型写下全部签名。缓存行不动：开库时缓存行
    /// 已经按现在的真相算好（上一次收尾之后没有攒着的东西），签名与它们相符。在调用方的写事务里；返回写了几个。
    pub fn write_type_signatures(&mut self) -> Result<usize, String> {
        self.writing()?;
        let Some(cfg) = self.cache_config()? else {
            return Ok(0);
        };
        self.write_type_signatures_with(&cfg)
    }

    /// 清掉这个集合的全部签名，按每个活着的笔记类型重写（整份物化与就地升级共用）。
    fn write_type_signatures_with(&mut self, cfg: &CacheConfig) -> Result<usize, String> {
        self.t
            .conn()
            .execute(CLEAR_TYPE_SIGS_SQL, [self.col])
            .map_err(sql)?;
        let types: BTreeSet<Ref> = {
            let ids: Vec<Ref> = {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT id FROM ent_ix WHERE col = ?1 AND kind = ?2 AND win = 1",
                    )
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, EntKind::NoteType as i64], |r| {
                        r.get::<_, Ref>(0)
                    })
                    .map_err(sql)?;
                rows.collect::<Result<_, _>>().map_err(sql)?
            };
            let mut out = BTreeSet::new();
            for id in ids {
                out.insert(self.canon(&id)?);
            }
            out
        };
        let mut n = 0;
        for t in &types {
            if let Some(sig) = self.type_signature(t, cfg)? {
                self.t
                    .set_derive_cfg(self.col, &type_sig_key(t), Some(&stored_type_sig(&sig)))?;
                n += 1;
            }
        }
        Ok(n)
    }

    fn type_info(&mut self, id: &Ref, cfg: &CacheConfig) -> Result<Option<TypeInfo>, String> {
        let Some((_, _, payload)) = self.definition(id)? else {
            return Ok(None);
        };
        let (lines, _) = self.live_lines(EntKind::NoteType, id)?;
        let stored: Vec<StoredEdit<'_>> =
            lines.iter().map(|(j, s)| (j.as_str(), *s, None)).collect();
        // 身份记录 / 修改不成形的笔记类型当作不在（同笔记，见 [Index::cache_pass]）。
        Ok(caches::type_info_of(&payload, &stored, cfg).ok())
    }

    /// 规范笔记 [n]（规范笔记类型 [nt]）在 `anki_members` 里的行（文件头「表」）：先删旧的，再按它现在的别名类与应有的卡
    /// [cards]（(规范卡, 规范模板, cloze 序号)）写。[all] = 全量物化（表已空，不删）。
    fn member_numbers(
        &self,
        n: &Ref,
        nt: &Ref,
        cards: &[(Ref, Ref, i64)],
        all: bool,
        tmpl_members: &mut HashMap<Ref, Vec<Ref>>,
    ) -> Result<(), String> {
        let conn = self.t.conn();
        if !all {
            conn.prepare_cached("DELETE FROM anki_members WHERE col = ?1 AND note = ?2")
                .map_err(sql)?
                .execute(params![self.col, n])
                .map_err(sql)?;
        }
        let put = |kind: EntKind, member: &Ref, canon: &Ref| -> Result<(), String> {
            conn.prepare_cached(
                "INSERT OR IGNORE INTO anki_members (col, kind, num, canon, note) VALUES (?1, ?2, ?3, ?4, ?5)",
            )
            .map_err(sql)?
            .execute(params![
                self.col,
                kind as i64,
                anki_numeric_id(&member.text()),
                canon,
                n
            ])
            .map_err(sql)?;
            Ok(())
        };
        let note_members = self.aliases_of(n)?;
        for m in &note_members {
            put(EntKind::Note, m, n)?;
        }
        // 配卡公式的一边：规范 ID 自己加出现过的成员（文件头「表」）。
        let side = |members: &[Ref], canon: &Ref| -> Vec<Id> {
            std::iter::once(canon)
                .chain(members)
                .filter_map(|r| match r {
                    Ref::Uuid(b) => Some(Id(*b)),
                    Ref::Text(_) => None,
                })
                .collect()
        };
        let notes = side(&note_members, n);
        for (card, tpl, ord) in cards {
            if !tmpl_members.contains_key(tpl) {
                let mut m = self.aliases_of(tpl)?;
                // 内置模板从不作为实体出现、别名表里没有它的带盐 ID：由笔记类型的成员按规则算回来（协议 3 给从没复习过
                // 的内置笔记的卡也发了号，那张卡的 ID 由带盐笔记 × 带盐模板配出）。
                let nt_members = self.aliases_of(nt)?;
                for x in builtin_template_members(nt, &nt_members, tpl) {
                    if !m.contains(&x) {
                        m.push(x);
                    }
                }
                tmpl_members.insert(tpl.clone(), m);
            }
            let tpls = side(&tmpl_members[tpl], tpl);
            for a in &notes {
                for t in &tpls {
                    let x = Ref::Uuid(rules::card(a, t, *ord).0);
                    if x != *card {
                        put(EntKind::Card, &x, card)?;
                    }
                }
            }
            for m in self.aliases_of(card)? {
                put(EntKind::Card, &m, card)?;
            }
        }
        Ok(())
    }

    fn set_note_language(&self, n: &Ref, language: &str) -> Result<(), String> {
        let conn = self.t.conn();
        if language.is_empty() {
            conn.prepare_cached("DELETE FROM note_languages WHERE col=?1 AND note=?2")
                .map_err(sql)?
                .execute(params![self.col, n])
                .map_err(sql)?;
        } else {
            conn.prepare_cached(
                "INSERT OR REPLACE INTO note_languages (col,note,language) VALUES (?1,?2,?3)",
            )
            .map_err(sql)?
            .execute(params![self.col, n, language])
            .map_err(sql)?;
        }
        Ok(())
    }

    /// 旧客户端可能已从新版同步过带语言的出处。读取同一份赢家，不从标题、标签猜测。
    pub(super) fn fill_note_languages(&mut self) -> Result<bool, String> {
        let ids = {
            let mut stmt = self
                .t
                .conn()
                .prepare_cached("SELECT id FROM notes WHERE col=?1 AND source_kind != ''")
                .map_err(sql)?;
            let rows = stmt
                .query_map([self.col], |r| r.get::<_, Ref>(0))
                .map_err(sql)?;
            rows.collect::<Result<Vec<_>, _>>().map_err(sql)?
        };
        let mut changed = false;
        for id in ids {
            if let Some((_, _, info)) = self.note_info(&id)? {
                if !info.source_language.is_empty() {
                    self.set_note_language(&id, &info.source_language)?;
                    changed = true;
                }
            }
        }
        Ok(changed)
    }

    fn delete_note_rows(&self, note: &Ref) -> Result<(), String> {
        let conn = self.t.conn();
        self.set_note_language(note, "")?;
        conn.prepare_cached("DELETE FROM notes WHERE col = ?1 AND id = ?2")
            .map_err(sql)?
            .execute(params![self.col, note])
            .map_err(sql)?;
        conn.prepare_cached("DELETE FROM anki_members WHERE col = ?1 AND note = ?2")
            .map_err(sql)?
            .execute(params![self.col, note])
            .map_err(sql)?;
        conn.prepare_cached("DELETE FROM cards WHERE col = ?1 AND note_id = ?2")
            .map_err(sql)?
            .execute(params![self.col, note])
            .map_err(sql)?;
        Ok(())
    }

    /// 只重算卡行里由标志寄存器定的列（[CardFlags]：牌组、暂停、搁置、旗标、新卡位置），[seeds]（规范卡 ID）只写过标志
    /// 键。标志沿血统继承，所以连同全部后继一起看；取值与整张重算（[Index::cache_lineage]）是同一个
    /// `registers::card_lineage_flags`。只写变了的行、把它们的笔记记进这一趟的变更记录。日志、统计行、`rwkv_last` 不读
    /// 不写——它们不是标志的函数。还没有卡行的不管（同整张重算：行由笔记那边建）。
    fn refresh_card_flags(
        &mut self,
        cfg: &CacheConfig,
        seeds: &BTreeSet<Ref>,
        out: &mut Settled,
    ) -> Result<(), String> {
        let mut links = Links::default();
        let targets: Vec<Ref> = self
            .link_closure(&mut links, seeds, Way::Succ)?
            .into_iter()
            .collect();
        for batch in targets.chunks(CARDS_PER_JOB * JOBS) {
            let own: BTreeSet<Ref> = batch.iter().cloned().collect();
            let mut lines: Vec<(String, Vec<(String, Option<i64>)>)> = Vec::new();
            for c in self.link_closure(&mut links, &own, Way::Pred)? {
                let (ls, _) = self.live_lines(EntKind::Card, &c)?;
                if !ls.is_empty() {
                    lines.push((c.text(), ls));
                }
            }
            let edits = stored_edits(lines.iter().map(|(c, ls)| (c, ls)));
            type Now = (String, bool, Option<i64>, i64, Option<i64>);
            let mut rows: Vec<(&Ref, Ref, Now)> = Vec::new();
            let mut want: Vec<(String, Option<String>, String)> = Vec::new();
            for c in batch {
                let row: Option<(Ref, Option<Ref>, Ref, bool, Option<i64>, i64, Option<i64>)> = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT c.note_id, n.deck_id, c.deck_id, c.suspended, c.buried_until_day, c.flag, c.new_position \
                         FROM cards c LEFT JOIN notes n ON n.col = c.col AND n.id = c.note_id \
                         WHERE c.col = ?1 AND c.id = ?2",
                    )
                    .map_err(sql)?
                    .query_row(params![self.col, c], |r| {
                        Ok((
                            r.get(0)?,
                            r.get(1)?,
                            r.get(2)?,
                            r.get(3)?,
                            r.get(4)?,
                            r.get(5)?,
                            r.get(6)?,
                        ))
                    })
                    .optional()
                    .map_err(sql)?;
                let Some((note, note_deck, deck, su, bu, fl, np)) = row else {
                    continue;
                };
                rows.push((c, note, (deck.text(), su, bu, fl, np)));
                want.push((
                    c.text(),
                    note_deck.map(|d| d.text()),
                    cfg.default_deck().to_owned(),
                ));
            }
            let flags = registers::card_lineage_flags(&edits, &want)?;
            for ((card, note, now), (_, f)) in rows.into_iter().zip(&flags) {
                let f = CardFlags::of(f)?;
                let same = CardFlags {
                    deck: &now.0,
                    suspended: now.1,
                    buried_until_day: now.2,
                    flag: now.3,
                    new_position: now.4,
                };
                if f == same {
                    continue;
                }
                self.t
                    .conn()
                    .prepare_cached(
                        "UPDATE cards SET deck_id = ?3, suspended = ?4, buried_until_day = ?5, flag = ?6, new_position = ?7 \
                         WHERE col = ?1 AND id = ?2",
                    )
                    .map_err(sql)?
                    .execute(params![
                        self.col,
                        card,
                        ref_of(f.deck),
                        f.suspended,
                        f.buried_until_day,
                        f.flag,
                        f.new_position,
                    ])
                    .map_err(sql)?;
                out.cache_cards += 1;
                self.cache_touched.insert(note);
            }
        }
        Ok(())
    }

    /// 重算 [notes] 这些笔记的行与它们应有的卡、[cards] 这些卡所在的连通分量的卡行、重放与统计行。[all] = 全量（表
    /// 已空，不读旧行）。返回整张重算过的卡（全量时不记）。
    fn cache_pass(
        &mut self,
        cfg: &CacheConfig,
        notes: BTreeSet<Ref>,
        cards: BTreeSet<Ref>,
        all: bool,
        out: &mut Settled,
    ) -> Result<Vec<Ref>, String> {
        // 归回的写入者表在这一趟里不变：按类拼行（`class.rs` [Index::class_lines]）每个实体都要它，读一次。
        self.pass_writers = Some(std::rc::Rc::new(self.writer_aliases()?));
        self.pass_rules_begin()?;
        // 整层重建不记别名查询（[Index::refresh_caches]）：要看全部 ID，都记下太占内存。
        if all {
            self.pass_memo = None;
        }
        let done = self.cache_pass_with(cfg, notes, cards, all, out);
        self.pass_writers = None;
        self.pass_rules = None;
        self.log_memo.borrow_mut().clear();
        done
    }

    fn cache_pass_with(
        &mut self,
        cfg: &CacheConfig,
        notes: BTreeSet<Ref>,
        mut cards: BTreeSet<Ref>,
        all: bool,
        out: &mut Settled,
    ) -> Result<Vec<Ref>, String> {
        let mut plans: HashMap<Ref, Plan> = HashMap::new();
        let mut types: HashMap<Ref, Option<TypeInfo>> = HashMap::new();
        // 模板的别名类（[Index::member_numbers]）：同一种笔记类型的笔记共用，一趟里只查一次。
        let mut tmpl_members: HashMap<Ref, Vec<Ref>> = HashMap::new();
        if !all {
            self.cache_touched.extend(notes.iter().cloned());
        }
        for n in &notes {
            let existing: Vec<Ref> = if all {
                Vec::new()
            } else {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached("SELECT id FROM cards WHERE col = ?1 AND note_id = ?2")
                    .map_err(sql)?;
                let rows = stmt
                    .query_map(params![self.col, n], |r| r.get::<_, Ref>(0))
                    .map_err(sql)?;
                rows.collect::<Result<_, _>>().map_err(sql)?
            };
            cards.extend(existing.iter().cloned());
            let Some((def_k, edited, info)) = self.note_info(n)? else {
                if !all {
                    self.delete_note_rows(n)?;
                }
                continue;
            };
            let tref = self.canon(&ref_of(&info.note_type))?;
            if !types.contains_key(&tref) {
                let ti = self.type_info(&tref, cfg)?;
                types.insert(tref.clone(), ti);
            }
            // 卡 ID 由笔记 ID 派生（`registers::card_id`）：笔记 ID 不是 UUID 时算不出，同不成形的身份记录。笔记 ID 与
            // 笔记类型视图里的模板 ID 都已是规范 ID，派生出来的就是规范卡 ID（`gen4_ids::rules::card` 同一个公式，别名表
            // 对出现过的卡的派生判定也是它），不查表：一张从没出现在操作里的卡别名表里没有行（文件头「别名」第 1 条）。
            let Ok(row) = note_row(&info, types[&tref].as_ref()) else {
                if !all {
                    self.delete_note_rows(n)?;
                }
                continue;
            };
            let def_wall = self.t.head_by_key(def_k)?.map_or(0, |h| h.wall);
            let updated = def_wall.max(edited).max(self.tag_time(n)?);
            self.t
                .conn()
                .prepare_cached(
                    "INSERT OR REPLACE INTO notes (col, id, note_type_id, guid, created_at, deck_id, deleted_at, \
                     term_key, reading_key, sort_field, tags_json, pending_decision, updated_at, media_refs, \
                     source_kind, source_title, anki_id, dupe_norm, source_key) \
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19)",
                )
                .map_err(sql)?
                .execute(params![
                    self.col,
                    n,
                    tref,
                    info.guid,
                    info.created_at,
                    info.deck.as_deref().map(ref_of),
                    info.deleted_at,
                    row.term,
                    row.reading,
                    row.sort,
                    row.tags,
                    info.pending,
                    updated,
                    row.media,
                    info.source_kind,
                    info.source_title,
                    row.anki_id,
                    row.dupe,
                    info.source_key,
                ])
                .map_err(sql)?;
            if !all || !info.source_language.is_empty() {
                self.set_note_language(n, &info.source_language)?;
            }
            out.cache_notes += 1;
            let expected: Vec<Ref> = row.expected.iter().map(|e| ref_of(&e.0)).collect();
            let shape: Vec<(Ref, Ref, i64)> = expected
                .iter()
                .zip(&row.expected)
                .map(|(c, (_, tpl, ord, _))| (c.clone(), ref_of(tpl), *ord))
                .collect();
            self.member_numbers(n, &tref, &shape, all, &mut tmpl_members)?;
            for c in existing.iter().filter(|c| !expected.contains(c)) {
                self.t
                    .conn()
                    .prepare_cached("DELETE FROM cards WHERE col = ?1 AND id = ?2")
                    .map_err(sql)?
                    .execute(params![self.col, c])
                    .map_err(sql)?;
            }
            for (c, (_, tpl, ord, empty)) in expected.into_iter().zip(&row.expected) {
                cards.insert(c.clone());
                plans.insert(
                    c,
                    Plan {
                        note: n.clone(),
                        template: ref_of(tpl),
                        ord: *ord,
                        hidden: row.gone || *empty,
                        created: info.created_at,
                        freq: row.freq,
                        note_deck: info.deck.clone(),
                    },
                );
            }
        }
        let comps = if all {
            self.all_components(&plans)?
        } else if cards.is_empty() {
            Vec::new()
        } else {
            self.dirty_components(&cards)?
        };
        let done: Vec<Ref> = if all {
            Vec::new()
        } else {
            comps.iter().flatten().cloned().collect()
        };
        let mut acc = StatAcc::default();
        let many = comps.iter().map(Vec::len).sum::<usize>() >= QUIET_CARDS;
        #[cfg(test)]
        let many = many && !super::cmd::writes::ONE_BY_ONE.get();
        if !many {
            self.cache_comps(cfg, comps, &plans, all, &mut acc, out, None)?;
        } else {
            // 卡行多时不逐行触发（[Truth::quiet]；这里只插入 / 就地改，删统计行的临时触发器没停）：该记给常驻读侧状态的
            // 按写下的行记，与触发器记下的是同一批（测试 `a_run_marks_what_the_triggers_would`）。
            let mut wrote = Wrote::default();
            let t = self.t;
            t.quiet(|| self.cache_comps(cfg, comps, &plans, all, &mut acc, out, Some(&mut wrote)))?;
            if let Some(hub) = t.study() {
                super::cmd::study::touch_cache_rows(hub, self.col, &wrote.cards, &wrote.at);
            }
        }
        let losers = anki_duplicate_log_ids(&acc.keys, &acc.owners, &acc.visible, &acc.note_of);
        for log in losers {
            let at = acc.at_of[&log];
            out.cache_stats -= 1;
            self.t
                .conn()
                .prepare_cached("DELETE FROM stats WHERE col = ?1 AND at = ?2 AND log = ?3")
                .map_err(sql)?
                .execute(params![self.col, at, ref_of(&log)])
                .map_err(sql)?;
        }
        Ok(done)
    }

    /// 这些卡（若干个完整的连通分量）的重放、卡行、统计行。库只在本线程上读写；中间的纯计算（拼日志行、重放、状态、统计
    /// 投影）按连通分量分给几个线程——各分量互不相干，怎么分结果都一样，写的顺序就是 [comps] 的顺序。
    #[allow(clippy::too_many_arguments)]
    fn cache_comps(
        &mut self,
        cfg: &CacheConfig,
        comps: Vec<Vec<Ref>>,
        plans: &HashMap<Ref, Plan>,
        all: bool,
        acc: &mut StatAcc,
        out: &mut Settled,
        mut wrote: Option<&mut Wrote>,
    ) -> Result<(), String> {
        let deck = cfg.default_deck();
        let total: usize = comps.iter().map(Vec::len).sum();
        let threads = std::thread::available_parallelism().map_or(1, |n| n.get());
        let mut job = CacheJob::default();
        if threads < 2 || total < 2 * CARDS_PER_JOB {
            for comp in comps {
                job.add(self.cache_job(comp, plans, all)?);
                if job.batch.len() >= CARDS_PER_JOB {
                    let o = std::mem::take(&mut job).compute(deck)?;
                    self.cache_write(o, all, acc, out, wrote.as_deref_mut())?;
                }
            }
            return self.cache_write(job.compute(deck)?, all, acc, out, wrote);
        }
        // 流水线：读好一份就交出去算，本线程接着读下一份；最早的一份算完了就写，不等一整批读完。在途的至多 [JOBS] 份，
        // 线程数与攒在内存里的日志随之有界。
        std::thread::scope(|scope| {
            let mut running: VecDeque<ScopedJoinHandle<'_, Result<CacheOut, String>>> =
                VecDeque::new();
            let mut comps = comps.into_iter().peekable();
            while let Some(comp) = comps.next() {
                job.add(self.cache_job(comp, plans, all)?);
                let last = comps.peek().is_none();
                if job.batch.len() < CARDS_PER_JOB && !last {
                    continue;
                }
                let full = std::mem::take(&mut job);
                running.push_back(scope.spawn(move || full.compute(deck)));
                while running
                    .front()
                    .is_some_and(|h| last || h.is_finished() || running.len() > JOBS)
                {
                    let Some(h) = running.pop_front() else { break };
                    let o = h.join().unwrap_or_else(|p| std::panic::resume_unwind(p))?;
                    self.cache_write(o, all, acc, out, wrote.as_deref_mut())?;
                }
            }
            Ok(())
        })
    }

    /// 一个连通分量读成 [CacheJob]。
    fn cache_job(
        &mut self,
        comp: Vec<Ref>,
        plans: &HashMap<Ref, Plan>,
        all: bool,
    ) -> Result<CacheJob, String> {
        Ok(CacheJob {
            cards: self.read_cards(&comp)?,
            targets: self.cache_targets(&comp, plans, all)?,
            batch: comp,
        })
    }

    /// 卡 [card] 的日志，`res` 是按血统重放写回的（与缓存层、协议 3 落库的日志行同一份）：它的 historyFrom 连通分量
    /// 整个重放一遍再取它那一段。读命令 `logs` / `entity_views` 用（G7-4）。
    pub(super) fn replayed_card_logs(&mut self, card: &Ref) -> Result<Vec<LogIn>, String> {
        let card = self.canon(card)?;
        Ok(self
            .replayed_logs(&BTreeSet::from([card.clone()]))?
            .remove(&card.text())
            .unwrap_or_default())
    }

    /// [replayed_card_logs] 的批量版：[cards]（规范 ID）所在的全部 historyFrom 连通分量一起重放一遍，返回分量里**每张**卡
    /// （规范 ID 文本）的日志（`res` 是重放写回的）。训练集 / 逐卡重放的读命令（`cmd/training.rs`，G7-4f）按批调，
    /// 不逐卡各重放一次整个分量。
    pub(super) fn replayed_logs(
        &mut self,
        cards: &BTreeSet<Ref>,
    ) -> Result<HashMap<String, Vec<LogIn>>, String> {
        let mut links = Links::default();
        let comp: Vec<Ref> = self.link_family(&mut links, cards)?.into_iter().collect();
        Ok(self.lineage(&comp)?.logs)
    }

    /// 卡 [tail] 当链尾的归属组（链尾 + 广度优先的全部前身，`group_lineage`）的日志，按组里卡的顺序、各卡按
    /// (发生时刻, 操作主键)，未经重放写回。写命令 `sched`（G7-3b，
    /// `cmd/writes_intent.rs`）据它算这张卡此刻的头状态——协议 3 `store/sync2/mod.rs` `group_of` 的新代版。
    pub(super) fn group_rows(&mut self, tail: &Ref) -> Result<Vec<LogIn>, String> {
        Ok(self.group(tail)?.0)
    }

    /// [group_rows] 连同归属组的笔记（规范 ID）：取链尾自己日志上记的（链尾的日志里最后一条记了笔记的），链尾没有就取
    /// 前身里第一条记了笔记的——协议 3 `group_of` 的同一条规则（换笔记类型不换笔记）。评分预览（`cmd/preview.rs`）用。
    #[allow(clippy::type_complexity)]
    pub(super) fn group(&mut self, tail: &Ref) -> Result<(Vec<LogIn>, Option<String>), String> {
        let tail = self.canon(tail)?;
        let lineage = {
            let mut preds = |c: &str| -> Result<Vec<String>, String> {
                let (ls, _) = self.live_lines(EntKind::Card, &ref_of(c))?;
                Ok(config::predecessors(&ls))
            };
            group_lineage(&tail.text(), &mut preds)?
        };
        let tail_text = tail.text();
        let mut out = Vec::new();
        let mut note: Option<Ref> = None;
        for c in &lineage {
            for l in self.card_logs(&ref_of(c))? {
                if l.note.is_some() && (note.is_none() || *c == tail_text) {
                    note = l.note.clone();
                }
                out.push(l);
            }
        }
        let note = note.map(|n| self.canon(&n).map(|c| c.text())).transpose()?;
        Ok((out, note))
    }

    /// 一批卡（若干个完整的 historyFrom 连通分量）：活着的修改行、生效的前身 / 后继、按链尾重放写回的日志。
    fn lineage(&mut self, batch: &[Ref]) -> Result<Lineage, String> {
        lineage_of(self.read_cards(batch)?)
    }

    /// 卡的活着的修改行（血统、标志、链尾都从它判）与日志。
    fn read_cards(&mut self, batch: &[Ref]) -> Result<Vec<CardIn>, String> {
        let mut out = Vec::with_capacity(batch.len());
        for c in batch {
            let (lines, _) = self.live_lines(EntKind::Card, c)?;
            let mut canon = HashMap::new();
            let logs = self
                .card_log_keys(c)?
                .into_iter()
                .map(|k| self.log_job(k, &mut canon))
                .collect::<Result<_, _>>()?;
            out.push(CardIn {
                card: c.text(),
                lines,
                logs,
            });
        }
        Ok(out)
    }

    /// [batch] 里有行的卡（[Target]）：这一趟算好的（[plans]），或（增量时）已有行、笔记没动的。
    fn cache_targets(
        &self,
        batch: &[Ref],
        plans: &HashMap<Ref, Plan>,
        all: bool,
    ) -> Result<Vec<Target>, String> {
        let mut targets: Vec<Target> = Vec::new();
        for c in batch {
            if let Some(p) = plans.get(c) {
                targets.push(Target {
                    card: c.clone(),
                    note: p.note.clone(),
                    template: p.template.clone(),
                    ord: p.ord,
                    hidden: p.hidden,
                    created: p.created,
                    freq: p.freq,
                    note_deck: p.note_deck.clone(),
                });
                continue;
            }
            if all {
                continue;
            }
            type Kept = (Ref, Ref, i64, bool, i64, Option<i64>);
            let row: Option<Kept> = {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT note_id, template_id, cloze_ord, hidden, note_created_at, freq_rank FROM cards \
                         WHERE col = ?1 AND id = ?2",
                    )
                    .map_err(sql)?;
                let mut rows = stmt.query(params![self.col, c]).map_err(sql)?;
                match rows.next().map_err(sql)? {
                    Some(r) => Some((
                        r.get(0).map_err(sql)?,
                        r.get(1).map_err(sql)?,
                        r.get(2).map_err(sql)?,
                        r.get::<_, i64>(3).map_err(sql)? != 0,
                        r.get(4).map_err(sql)?,
                        r.get(5).map_err(sql)?,
                    )),
                    None => None,
                }
            };
            let Some((note, template, ord, hidden, created, freq)) = row else {
                continue;
            };
            let n: Option<(Option<Ref>, i64)> = {
                let mut stmt = self
                    .t
                    .conn()
                    .prepare_cached(
                        "SELECT deck_id, created_at FROM notes WHERE col = ?1 AND id = ?2",
                    )
                    .map_err(sql)?;
                let mut rows = stmt.query(params![self.col, note]).map_err(sql)?;
                match rows.next().map_err(sql)? {
                    Some(r) => Some((r.get(0).map_err(sql)?, r.get(1).map_err(sql)?)),
                    None => None,
                }
            };
            targets.push(Target {
                card: c.clone(),
                note,
                template,
                ord,
                hidden,
                created: n.as_ref().map_or(created, |n| n.1),
                freq,
                note_deck: n.and_then(|n| n.0).map(|d| d.text()),
            });
        }
        Ok(targets)
    }

    /// [CacheOut] 落库：卡行、统计行。
    fn cache_write(
        &mut self,
        o: CacheOut,
        all: bool,
        acc: &mut StatAcc,
        out: &mut Settled,
        mut wrote: Option<&mut Wrote>,
    ) -> Result<(), String> {
        let conn = self.t.conn();
        let mut card_st = conn
            .prepare_cached(
                "INSERT OR REPLACE INTO cards (col, id, note_id, template_id, cloze_ord, deck_id, suspended, \
                     buried_until_day, flag, hidden, queue, due_day, due_at, scheduled_days, reps, lapses, stability, \
                     difficulty, last_reviewed_at, last_log_id, scheduler, note_created_at, new_position, freq_rank, anki_id) \
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19, ?20, \
                     ?21, ?22, ?23, ?24, ?25)",
            )
            .map_err(sql)?;
        let mut rwkv_st = conn
            .prepare_cached(
                "INSERT OR REPLACE INTO rwkv_last (col, card, at, rating, rtype) VALUES (?1, ?2, ?3, ?4, ?5)",
            )
            .map_err(sql)?;
        let mut rdel_st = conn
            .prepare_cached("DELETE FROM rwkv_last WHERE col = ?1 AND card = ?2")
            .map_err(sql)?;
        let mut sdel_st = conn
            .prepare_cached("DELETE FROM stats WHERE col = ?1 AND card = ?2")
            .map_err(sql)?;
        let mut stat_st = conn
            .prepare_cached(
                "INSERT INTO stats (col, at, log, card, utc_offset_min, rating, kind, duration_ms, prev_due_day, \
                     maturity_delta) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10) \
                     ON CONFLICT (col, at, log) DO UPDATE SET card = excluded.card, \
                     utc_offset_min = excluded.utc_offset_min, rating = excluded.rating, kind = excluded.kind, \
                     duration_ms = excluded.duration_ms, prev_due_day = excluded.prev_due_day, \
                     maturity_delta = excluded.maturity_delta",
            )
            .map_err(sql)?;
        for (t, m, rwkv) in &o.cards {
            let r = card_row(m)?;
            let s = r.state;
            let card = t.card.text();
            card_st
                .execute(params![
                    self.col,
                    t.card,
                    t.note,
                    t.template,
                    t.ord,
                    ref_of(r.flags.deck),
                    r.flags.suspended,
                    r.flags.buried_until_day,
                    r.flags.flag,
                    t.hidden,
                    r.queue,
                    s.due_day,
                    s.due_at,
                    s.scheduled_days,
                    s.reps,
                    s.lapses,
                    s.memory.map(|m| m.0),
                    s.memory.map(|m| m.1),
                    s.last_reviewed_at,
                    s.last_log_id.as_deref().map(ref_of),
                    s.scheduler,
                    t.created,
                    r.flags.new_position,
                    t.freq,
                    crate::store::schema::anki_numeric_id(&card),
                ])
                .map_err(sql)?;
            out.cache_cards += 1;
            if let Some(w) = wrote.as_deref_mut() {
                w.cards.push(t.card.clone());
            }
            match rwkv {
                Some((at, rating, rtype)) => rwkv_st
                    .execute(params![self.col, t.card, at, rating, rtype])
                    .map_err(sql)?,
                None => rdel_st.execute(params![self.col, t.card]).map_err(sql)?,
            };
            if !all {
                self.cache_touched.insert(t.note.clone());
            }
        }
        // 有效复习投影：每组的投影行、Anki 副本的轻量键。
        if !all {
            for c in &o.batch {
                sdel_st.execute(params![self.col, c]).map_err(sql)?;
            }
        }
        let mut rows: Vec<(i64, Ref, Ref, history::StatRow)> = Vec::new();
        for (o, stats) in o.stats {
            let owner = ref_of(&o);
            for mut r in stats {
                acc.at_of.insert(r.log_id.clone(), r.occurred_at);
                if let Some(event) = r.anki_event {
                    acc.keys.push(AnkiStatKey {
                        event,
                        owner: acc.owners.len(),
                        log_id: r.log_id.clone(),
                        order_id: r.order_id.take(),
                    });
                }
                rows.push((r.occurred_at, ref_of(&r.log_id), owner.clone(), r));
            }
            acc.owners.push(o);
        }
        // 按主键序写；稳定排序：同一条日志出现两次时仍是后一个归属组盖前一个。
        rows.sort_by(|a, b| (a.0, &a.1).cmp(&(b.0, &b.1)));
        for (_, log, owner, r) in &rows {
            stat_st
                .execute(params![
                    self.col,
                    r.occurred_at,
                    log,
                    owner,
                    r.utc_off,
                    r.rating,
                    r.kind,
                    r.dur,
                    r.prev_due_day,
                    r.maturity_delta,
                ])
                .map_err(sql)?;
            if let Some(w) = wrote.as_deref_mut() {
                w.at.insert(r.occurred_at);
            }
            out.cache_stats += 1;
        }
        acc.visible.extend(o.visible);
        acc.note_of.extend(o.note_of);
        Ok(())
    }
}

impl CacheJob {
    fn add(&mut self, other: CacheJob) {
        self.batch.extend(other.batch);
        self.cards.extend(other.cards);
        self.targets.extend(other.targets);
    }

    /// 重放、卡的状态、统计归属与投影。纯计算，不碰库。
    fn compute(self, default_deck: &str) -> Result<CacheOut, String> {
        let CacheJob {
            batch,
            cards,
            targets,
        } = self;
        let Lineage {
            lines,
            logs,
            preds,
            succs,
        } = lineage_of(cards)?;
        let stored_of = |lineage: &[String]| -> Vec<StoredLog<'_>> {
            let mut s: Vec<StoredLog<'_>> = Vec::new();
            for c in lineage {
                for l in logs.get(c).into_iter().flatten() {
                    s.push(l.stored());
                }
            }
            s
        };
        let card_edits = stored_edits(&lines);
        let want: Vec<(String, Option<String>, String)> = targets
            .iter()
            .map(|t| (t.card.text(), t.note_deck.clone(), default_deck.to_owned()))
            .collect();
        let flags = registers::card_lineage_flags(&card_edits, &want)?;
        let mut visible: HashSet<String> = HashSet::new();
        let mut note_of: HashMap<String, String> = HashMap::new();
        let mut out = Vec::with_capacity(targets.len());
        for (t, (lineage, flags)) in targets.into_iter().zip(flags) {
            let m = Material::of(flags, &stored_of(&lineage))?;
            let mut by_card = LogsByCard::default();
            for c in &lineage {
                for l in logs.get(c).into_iter().flatten() {
                    by_card.push(c.clone(), l.k, l.stored())?;
                }
            }
            let rwkv = by_card.rwkv_last(&lineage);
            let card = t.card.text();
            if !t.hidden {
                visible.insert(card.clone());
            }
            note_of.insert(card, t.note.text());
            out.push((t, m, rwkv));
        }
        // 有效复习投影的归属组。
        let mut descendants: HashMap<String, BTreeSet<String>> = HashMap::new();
        let texts: Vec<String> = batch.iter().map(Ref::text).collect();
        let linked: Vec<(String, Option<String>, String)> = texts
            .iter()
            .filter(|c| preds.get(*c).is_some_and(|p| !p.is_empty()) || succs.contains_key(*c))
            .map(|c| (c.clone(), None, default_deck.to_owned()))
            .collect();
        for ((c, ..), (lineage, _)) in linked
            .iter()
            .zip(registers::card_lineage_flags(&card_edits, &linked)?)
        {
            add_descendants(c, lineage, &mut descendants);
        }
        let (order, groups) = stat_groups(&sorted_ids(&texts), &visible, &descendants);
        let mut stats = Vec::with_capacity(order.len());
        for o in order {
            let rows = history::stats_from_stored(&stored_of(&groups[&o]))?;
            stats.push((o, rows));
        }
        Ok(CacheOut {
            batch,
            cards: out,
            visible,
            note_of,
            stats,
        })
    }
}

/// 一批卡（若干个完整的 historyFrom 连通分量）：活着的修改行、生效的前身 / 后继、按链尾重放写回的日志。纯计算，不碰库。
fn lineage_of(cards: Vec<CardIn>) -> Result<Lineage, String> {
    let batch: Vec<String> = cards.iter().map(|c| c.card.clone()).collect();
    let mut lines: BTreeMap<String, Vec<(String, Option<i64>)>> = BTreeMap::new();
    let mut logs: HashMap<String, Vec<LogIn>> = HashMap::new();
    for c in cards {
        if !c.lines.is_empty() {
            lines.insert(c.card.clone(), c.lines);
        }
        let ls = c
            .logs
            .into_iter()
            .map(LogJob::finish)
            .collect::<Result<_, _>>()?;
        logs.insert(c.card, ls);
    }
    // 生效的前身（`historyFrom/<前身>` 为 true），与它反过来的后继。
    let mut preds: HashMap<String, Vec<String>> = HashMap::new();
    let mut succs: HashMap<String, Vec<String>> = HashMap::new();
    for (c, ls) in &lines {
        // 修改行已是规范形（键里的 `historyFrom/<卡>` 也归了一），前身就是规范卡 ID。
        let ps: Vec<String> = config::predecessors(ls);
        for p in &ps {
            succs.entry(p.clone()).or_default().push(c.clone());
        }
        preds.insert(c.clone(), ps);
    }
    for s in succs.values_mut() {
        s.sort();
        s.dedup();
    }
    // 重放：每个链尾的归属组按链尾 ID 升序各重放一遍，结果写回日志行（后一组为准）。
    let mut tails: BTreeSet<String> = BTreeSet::new();
    for c in &batch {
        tails.extend(tails_with(c, &mut |x| {
            Ok(succs.get(x).cloned().unwrap_or_default())
        })?);
    }
    let mut replayed: HashMap<(String, usize), String> = HashMap::new();
    for tail in &tails {
        let lineage = group_lineage(tail, &mut |x| Ok(preds.get(x).cloned().unwrap_or_default()))?;
        let mut at: Vec<(String, usize)> = Vec::new();
        let mut rows: Vec<Row<'_>> = Vec::new();
        for c in &lineage {
            for (i, l) in logs.get(c).into_iter().flatten().enumerate() {
                at.push((c.clone(), i));
                rows.push(l.replay_row());
            }
        }
        if rows.is_empty() {
            continue;
        }
        for (k, new) in replay(&rows)?.rows.into_iter().enumerate() {
            if let Some(json) = new {
                replayed.insert(at[k].clone(), json);
            }
        }
    }
    for ((c, i), json) in replayed {
        if let Some(l) = logs.get_mut(&c).and_then(|ls| ls.get_mut(i)) {
            l.json = json;
        }
    }
    Ok(Lineage {
        lines,
        logs,
        preds,
        succs,
    })
}

#[cfg(test)]
mod tests {
    use proptest::prelude::*;
    use rusqlite::Connection;
    use serde_json::{Value, json};

    use super::CFG_KEY;
    use crate::gen4::op::tests::{id, native_edit};
    use crate::gen4::op::{Body4, Edit4, Log4};
    use crate::store::gen4::derive::tests::{assert_rebuild_is_identity, native, note, op, with};
    use crate::store::gen4::derive::{Index, Ref, Settled};
    use crate::store::gen4::parity::{cell, imported};
    use crate::store::gen4::truth::{TRUST_PENDING, Truth};
    use crate::store::sync2::config::default_deck_id;
    use crate::store::sync2::tests::{Bucket, DAY, Device, P, deck_entity, edit, review};
    use crate::sync2::id::Key;
    use crate::sync2::op::{EntKind, Intent};

    const T0: i64 = 1_700_000_000_000;
    const N1: &str = "0193a1b2-0000-7000-8000-0000000000a1";
    const N2: &str = "0193a1b2-0000-7000-8000-0000000000a2";
    const N3: &str = "0193a1b2-0000-7000-8000-0000000000a3";

    /// 一条查询的结果，每格按对拍的文本形（16 字节 ID 写成 UUID 文本）。
    fn rows(conn: &Connection, sql: &str) -> Vec<Vec<String>> {
        let mut stmt = conn.prepare(sql).unwrap();
        let n = stmt.column_count();
        let mut out = Vec::new();
        let mut rs = stmt.query([]).unwrap();
        while let Some(r) = rs.next().unwrap() {
            out.push((0..n).map(|i| cell(r.get_ref(i).unwrap())).collect());
        }
        out
    }

    fn strs<const N: usize>(rs: &[[&str; N]]) -> Vec<Vec<String>> {
        rs.iter()
            .map(|r| r.iter().map(|s| (*s).to_owned()).collect())
            .collect()
    }

    fn blob(uuid: &str) -> String {
        format!("x'{}'", uuid.replace('-', ""))
    }

    fn card_of(note: &str, template: &str, ord: i64) -> String {
        crate::registers::card_id(note, template, ord).unwrap()
    }

    // ---------------------------------------------------------------- 协议 3 的场景灌进新代

    /// 一开始就在协议 3 上的设备（没有旧行要迁）。
    fn fresh(name: &str) -> Device {
        let d = Device::new(name);
        d.core.sync2_identity(P, T0).unwrap();
        d.core.sync2_migrate(P, T0, None).unwrap();
        d
    }

    fn p3_note(id: &str, nt: &str) -> Value {
        json!({"t": "entity", "x": {"id": id, "p": P, "k": "note", "d": {"createdAt": 1, "guid": id, "noteTypeId": nt}}})
    }

    fn p3_note_type(id: &str, kind: &str) -> Value {
        json!({"t": "entity", "x": {"id": id, "p": P, "k": "notetype", "d": {"createdAt": 1, "ntKind": kind}}})
    }

    fn anki_review(id: &str, card: &str, rid: i64) -> Value {
        json!({"t": "log", "x": {
            "id": id, "p": P, "card": card, "kind": "review", "rating": 3, "hlc": format!("{rid}:0:anki"),
            "at": rid, "ts": "wall", "origin": "anki", "ankiId": rid, "rtype": "review", "dur": 5000, "utcOff": 0,
            "rollover": 4, "alg": "anki",
            "res": {"queue": "review", "ivl": 3, "step": 0, "reps": 1, "lapses": 0, "scheduler": "fushi", "dueDay": 1}
        }})
    }

    /// 协议 3 的一个库灌进新代：笔记行（字段 / 标签 / 牌组 / 删除）、卡 = 笔记 × 模板（含填空）、血统、重放（评分、
    /// undo）、同一次 Anki 复习的两份副本只算一份——行与协议 3 的 `caches::rebuild` 逐列相同（`imported` 里对拍、
    /// 重建两遍、换一种到达方式逐条维护都查过），这里再钉几个值。
    #[test]
    fn a_protocol_3_library_gives_the_same_note_card_and_stat_rows() {
        let d = fresh("g4cache");
        let deck = default_deck_id(P);
        let fdef = |name: &str| json!({"name": name, "ord": 0});
        let tdef =
            |name: &str, ord: i64, front: &str| json!({"name": name, "ord": ord, "front": front});
        d.apply(
            T0,
            vec![
                deck_entity(&deck),
                p3_note_type("NT", "standard"),
                edit("notetype", "NT", "fieldDef/fa", fdef("Expression")),
                edit(
                    "notetype",
                    "NT",
                    "tmplDef/t1",
                    tdef("A", 0, "{{Expression}}"),
                ),
                edit(
                    "notetype",
                    "NT",
                    "tmplDef/t2",
                    tdef("B", 1, "{{Expression}}"),
                ),
                p3_note_type("NC", "cloze"),
                edit("notetype", "NC", "fieldDef/fx", fdef("Text")),
                edit(
                    "notetype",
                    "NC",
                    "tmplDef/tc",
                    tdef("Cloze", 0, "{{cloze:Text}}"),
                ),
                p3_note(N1, "NT"),
                edit("note", N1, "f/fa", json!("猫")),
                edit("note", N1, "tags", json!(["b", "a"])),
                p3_note(N2, "NC"),
                edit("note", N2, "f/fx", json!("{{c1::a}} {{c2::b}}")),
                p3_note(N3, "NT"),
                edit("note", N3, "f/fa", json!("犬")),
            ],
        );
        let (c1, c2) = (card_of(N1, "t1", 0), card_of(N1, "t2", 0));
        let z1 = card_of(N2, "tc", 1);
        d.apply(T0 + 10, vec![review("r1", &c1, T0 + 10, 3, "learn")]);
        d.apply(T0 + DAY, vec![review("r2", &c1, T0 + DAY, 3, "review")]);
        d.apply(
            T0 + DAY + 5,
            vec![json!({"t": "log", "x": {
                "id": "u1", "p": P, "card": c1, "kind": "undo", "revokes": "r2",
                "hlc": format!("{}:0:dart", T0 + DAY + 5), "at": T0 + DAY + 5, "ts": "anchored", "origin": "fushi",
                "rtype": "manual", "utcOff": 0, "rollover": 4, "fv": 1
            }})],
        );
        d.apply(
            T0 + DAY + 10,
            vec![edit("card", &c2, &format!("historyFrom/{c1}"), json!(true))],
        );
        d.apply(
            T0 + DAY + 20,
            vec![edit("note", N3, "deleted", json!(T0 + DAY + 20))],
        );
        // 同一条 revlog 落在两张没有血统的卡上（一张不属于任何笔记）。
        let rid = T0 - 1000;
        d.apply(
            T0 + DAY + 30,
            vec![anki_review("a1", &z1, rid), anki_review("a2", "ZZ", rid)],
        );
        let (conn, diff) = imported(&d);
        assert!(diff.is_empty(), "{diff:?}");
        assert_eq!(
            rows(
                &conn,
                "SELECT id, note_type_id, deleted_at IS NOT NULL FROM notes ORDER BY note_type_id, created_at, guid",
            ),
            strs(&[[N2, "NC", "0"], [N1, "NT", "0"], [N3, "NT", "1"]])
        );
        let cards = |note: &str| -> Vec<Vec<String>> {
            rows(
                &conn,
                &format!(
                    "SELECT template_id, cloze_ord, hidden FROM cards WHERE note_id = {} ORDER BY template_id, cloze_ord",
                    blob(note)
                ),
            )
        };
        assert_eq!(cards(N1), strs(&[["t1", "0", "0"], ["t2", "0", "0"]]));
        assert_eq!(cards(N2), strs(&[["tc", "1", "0"], ["tc", "2", "0"]]));
        assert_eq!(cards(N3), strs(&[["t1", "0", "1"], ["t2", "0", "1"]]));
        // r2 被撤销：前身与继承它的后继都只有 r1。
        let state = |card: &str| -> Vec<Vec<String>> {
            rows(
                &conn,
                &format!(
                    "SELECT reps, last_log_id FROM cards WHERE id = {}",
                    blob(card)
                ),
            )
        };
        assert_eq!(state(&c1), strs(&[["1", "r1"]]));
        assert_eq!(state(&c2), strs(&[["1", "r1"]]));
        // 统计：日志所属的卡可见就归它自己（`caches::stat_groups`），后继继承历史不重复计；两份 Anki 副本只留归属卡
        // 可见的那份。
        assert_eq!(
            rows(&conn, "SELECT log, card FROM stats ORDER BY at, log"),
            strs(&[["a1", z1.as_str()], ["r1", c1.as_str()]])
        );
    }

    /// 删除被并发改动扣住时笔记照常显示；清除抹掉内容，身份记录留着（协议 3 `purge_entity` 同），笔记行还在、内容空。
    #[test]
    fn held_deletes_keep_the_note_and_purges_drop_it() {
        let deck = default_deck_id(P);
        let (a, b) = (fresh("g4ca"), fresh("g4cb"));
        let mut bucket = Bucket::default();
        a.apply(
            T0,
            vec![
                deck_entity(&deck),
                p3_note_type("NT", "standard"),
                edit(
                    "notetype",
                    "NT",
                    "fieldDef/fa",
                    json!({"name": "E", "ord": 0}),
                ),
                edit(
                    "notetype",
                    "NT",
                    "tmplDef/t1",
                    json!({"name": "A", "ord": 0, "front": "{{E}}"}),
                ),
                p3_note(N1, "NT"),
                edit("note", N1, "f/fa", json!("v1")),
            ],
        );
        a.sync(&mut bucket, "loc", T0);
        b.sync(&mut bucket, "loc", T0);
        a.apply(T0 + 1, vec![edit("note", N1, "deleted", json!(T0 + 1))]);
        b.apply(T0 + 2, vec![edit("note", N1, "f/fa", json!("edited on B"))]);
        for _ in 0..2 {
            a.sync(&mut bucket, "loc", T0 + 3);
            b.sync(&mut bucket, "loc", T0 + 3);
        }
        let (conn, diff) = imported(&a);
        assert!(diff.is_empty(), "{diff:?}");
        assert_eq!(
            rows(
                &conn,
                "SELECT deleted_at, (SELECT COUNT(*) FROM cards WHERE hidden = 0) FROM notes"
            ),
            strs(&[["∅", "1"]])
        );
        a.core.sync2_purge(P, "note", N1, T0 + 4).unwrap();
        let (conn, diff) = imported(&a);
        assert!(diff.is_empty(), "{diff:?}");
        assert_eq!(
            rows(&conn, "SELECT sort_field, tags_json FROM notes"),
            strs(&[["", "[]"]])
        );
    }

    // ---------------------------------------------------------------- 原生操作

    const FA: u8 = 0x41;
    const T1: u8 = 0x51;
    const T2: u8 = 0x52;
    const NT: u8 = 0x7a;
    const DECK: u8 = 0x0d;

    fn entity(kind: EntKind, key: Key, data: Value) -> Body4 {
        Body4::Entity {
            kind,
            id: key,
            data: data.to_string(),
        }
    }

    fn set(kind: EntKind, entity: Key, key: &str, value: Value) -> Body4 {
        Body4::Edit(Edit4 {
            kind,
            entity,
            key: key.to_owned(),
            value: value.to_string(),
            ..native_edit()
        })
    }

    fn uuid(b: u8) -> Key {
        Key::Uuid(id(b))
    }

    fn card(template: u8) -> Key {
        Key::of(&card_of(&note().text(), &id(template).text(), 0))
    }

    /// 一条评分。没有配置快照（`sc`），重放不重算、按作者给的结果（[reps]）走——这里测的是哪些日志生效、算在哪张卡上。
    fn log(lid: u8, template: u8, at: i64, rating: i64, rtype: &str, reps: i64) -> Body4 {
        Body4::Log(Log4 {
            id: uuid(lid),
            card: card(template),
            note: None,
            kind: "review".into(),
            rating: Some(rating),
            revokes: None,
            at,
            ts: 1,
            origin: "fushi".into(),
            rtype: rtype.into(),
            dur: 1000,
            params: None,
            alg: None,
            utc_off: 0,
            rollover: 4,
            anki_id: None,
            fv: 1,
            intent: Intent::Answer,
            res: Some(
                json!({"queue": "review", "dueDay": 20_000 + reps, "ivl": 1, "step": 0, "reps": reps, "lapses": 0,
                       "scheduler": "fushi", "lastReviewedAt": at})
                .to_string(),
            ),
            extra: "{}".into(),
            hlc: None,
            server_time: None,
        })
    }

    fn undo(lid: u8, template: u8, at: i64, revokes: u8) -> Body4 {
        let Body4::Log(mut l) = log(lid, template, at, 0, "manual", 0) else {
            unreachable!()
        };
        l.kind = "undo".into();
        l.rating = None;
        l.revokes = Some(uuid(revokes));
        l.intent = Intent::Absolute;
        l.res = None;
        Body4::Log(l)
    }

    fn tag(t: &str) -> Body4 {
        Body4::TagAdd {
            note: note(),
            tag: t.to_owned(),
        }
    }

    fn field() -> String {
        format!("f/{}", id(FA).text())
    }

    /// 一台设备的一步：(seq, HLC 物理时刻, 见过的别的设备, 操作体)。
    type Step = (u64, i64, Vec<(u8, u64)>, Body4);

    /// 设备 a1：牌组、笔记类型（一个字段、两个模板）、笔记、字段、标签、两条评分；设备 b2：与 a1 并发改同一字段、
    /// 再评一次、撤销 a1 的第二条、第二张卡继承第一张、加标签。
    fn script() -> (Vec<Step>, Vec<Step>) {
        let n = note;
        let nt_key = |k: &str, b: u8| format!("{k}/{}", id(b).text());
        let a: Vec<Step> = vec![
            (
                1,
                100,
                vec![],
                entity(
                    EntKind::Deck,
                    uuid(DECK),
                    json!({"createdAt": 1, "builtin": "default"}),
                ),
            ),
            (
                2,
                200,
                vec![],
                entity(
                    EntKind::NoteType,
                    uuid(NT),
                    json!({"createdAt": 1, "ntKind": "standard"}),
                ),
            ),
            (
                3,
                300,
                vec![],
                set(
                    EntKind::NoteType,
                    uuid(NT),
                    &nt_key("fieldDef", FA),
                    json!({"name": "E", "ord": 0}),
                ),
            ),
            (
                4,
                400,
                vec![],
                set(
                    EntKind::NoteType,
                    uuid(NT),
                    &nt_key("tmplDef", T1),
                    json!({"name": "A", "ord": 0, "front": "{{E}}"}),
                ),
            ),
            (
                5,
                500,
                vec![],
                set(
                    EntKind::NoteType,
                    uuid(NT),
                    &nt_key("tmplDef", T2),
                    json!({"name": "B", "ord": 1, "front": "{{E}}"}),
                ),
            ),
            (
                6,
                600,
                vec![],
                entity(
                    EntKind::Note,
                    n(),
                    json!({"createdAt": 1, "guid": "g", "noteTypeId": id(NT).text()}),
                ),
            ),
            (
                7,
                700,
                vec![],
                set(EntKind::Note, n(), &field(), json!("猫")),
            ),
            (8, 800, vec![], tag("x")),
            (9, T0, vec![], log(0x91, T1, T0, 3, "learn", 1)),
            (
                10,
                T0 + 2 * DAY,
                vec![],
                log(0x92, T1, T0 + 2 * DAY, 3, "review", 3),
            ),
        ];
        let b: Vec<Step> = vec![
            (
                1,
                150,
                vec![(0xa1, 6)],
                set(EntKind::Note, n(), &field(), json!("犬")),
            ),
            (
                2,
                T0 + DAY,
                vec![(0xa1, 9)],
                log(0x93, T1, T0 + DAY, 2, "review", 2),
            ),
            (
                3,
                T0 + 3 * DAY,
                vec![(0xa1, 10)],
                undo(0x94, T1, T0 + 3 * DAY, 0x92),
            ),
            (
                4,
                T0 + 3 * DAY + 1,
                vec![(0xa1, 10)],
                set(
                    EntKind::Card,
                    card(T2),
                    &format!("historyFrom/{}", card(T1).text()),
                    json!(true),
                ),
            ),
            (5, 550, vec![(0xa1, 8)], tag("y")),
        ];
        (a, b)
    }

    fn put_cfg(t: &Truth<'_>, col: i64) {
        let cfg = json!({"defaultDeck": id(DECK).text()}).to_string();
        t.tx(|t| t.set_derive_cfg(col, CFG_KEY, Some(&cfg)))
            .unwrap();
    }

    fn land(t: &Truth<'_>, ix: &mut Index<'_, '_>, col: i64, dev: u8, step: &Step) {
        native(t, ix, col, &op(dev, step.0, step.1, &step.2, &step.3));
    }

    #[test]
    fn source_languages_follow_note_edits_and_rebuild() {
        with(|t, col| {
            put_cfg(t, col);
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for step in &a {
                    land(t, &mut ix, col, 0xa1, step);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let read = || rows(t.conn(), "SELECT language FROM note_languages");
            assert!(read().is_empty(), "no inference from the headword");
            let update = |seq: u64, value: Value| {
                t.tx(|t| {
                    let mut ix = Index::new(t, col);
                    land(
                        t,
                        &mut ix,
                        col,
                        0xa1,
                        &(
                            seq,
                            T0 + 3 * DAY + seq as i64,
                            vec![],
                            set(EntKind::Note, note(), "source", value),
                        ),
                    );
                    ix.settle()?;
                    Ok(())
                })
                .unwrap();
            };
            update(11, json!({"kind":"book","sourceLanguage":"ES-MX"}));
            assert_eq!(read(), strs(&[["es"]]));
            t.tx(|t| {
                t.conn()
                    .execute_batch("DELETE FROM note_languages")
                    .unwrap();
                assert!(Index::new(t, col).fill_note_languages()?);
                Ok(())
            })
            .unwrap();
            assert_eq!(read(), strs(&[["es"]]));
            update(12, json!({"kind":"book"}));
            assert!(read().is_empty());
        });
    }

    #[test]
    fn native_ops_materialize_notes_cards_replay_and_stats() {
        with(|t, col| {
            put_cfg(t, col);
            let (a, b) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                for s in &b {
                    land(t, &mut ix, col, 0xb2, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let conn = t.conn();
            // 并发写同一字段：HLC 大的胜（a1 的 700）；内容最后被改的时刻 = 活着的写入与没清除的标签里最大的 HLC
            // 物理时刻（a1 的标签 800）。
            assert_eq!(
                rows(
                    conn,
                    "SELECT sort_field, tags_json, updated_at, deleted_at FROM notes"
                ),
                strs(&[["猫", r#"["y","x"]"#, "800", "∅"]])
            );
            let (c1, c2) = (card(T1).text(), card(T2).text());
            // 评分 0x91、0x93 生效，0x92 被撤销；第二张卡继承第一张的历史。
            let st = |c: &str| -> Vec<Vec<String>> {
                rows(
                    conn,
                    &format!(
                        "SELECT reps, last_log_id, hidden FROM cards WHERE id = {}",
                        blob(c)
                    ),
                )
            };
            let last = id(0x93).text();
            assert_eq!(st(&c1), strs(&[["2", last.as_str(), "0"]]));
            assert_eq!(st(&c2), strs(&[["2", last.as_str(), "0"]]));
            let (r1, r3) = (id(0x91).text(), id(0x93).text());
            assert_eq!(
                rows(conn, "SELECT log, card FROM stats ORDER BY at"),
                strs(&[[r1.as_str(), c1.as_str()], [r3.as_str(), c1.as_str()]])
            );
            assert_rebuild_is_identity(t, col);
            assert_note_keys_refresh_restores(t, col);
        });
    }

    /// 只重算笔记行里由类型派生的列（[super::Index::refresh_note_keys]：只按类读那几个字段寄存器）与整条物化同值：把这几列
    /// 写坏，按全部笔记类型重算回来之后与整层重建逐行相同（BUG-6145）。并发写同一字段、字段 ID 带盐（键里的字段 ID 不是
    /// 规范 ID）的场景各调一次。
    fn assert_note_keys_refresh_restores(t: &Truth<'_>, col: i64) {
        t.tx(|t| {
            t.conn()
                .execute(
                    "UPDATE notes SET term_key = 'x', reading_key = 'x', sort_field = 'x', dupe_norm = 'x' \
                     WHERE col = ?1",
                    [col],
                )
                .unwrap();
            let mut ix = Index::new(t, col);
            let cfg = ix.cache_config()?.expect("cache config");
            let types: std::collections::BTreeSet<Ref> = {
                let mut stmt = t
                    .conn()
                    .prepare("SELECT DISTINCT note_type_id FROM notes WHERE col = ?1")
                    .unwrap();
                stmt.query_map([col], |r| r.get(0))
                    .unwrap()
                    .map(|r| r.unwrap())
                    .collect()
            };
            let n = rows(t.conn(), "SELECT COUNT(*) FROM notes")[0][0].clone();
            let changed = ix.refresh_note_keys(
                &cfg,
                &types,
                &Default::default(),
                &mut Settled::default(),
            )?;
            assert_eq!(changed.to_string(), n, "写坏的行都重算了");
            Ok(())
        })
        .unwrap();
        assert_rebuild_is_identity(t, col);
    }

    /// 不可信设备的删除不落、确认之后落（卡随笔记隐藏）；与删除并发的内容改动把它扣住；清除抹掉内容（笔记行留着、
    /// 字段与标签空）。每一步逐条维护的结果都与整份重建相同。
    #[test]
    fn distrusted_held_and_purged_deletes_reach_the_caches() {
        with(|t, col| {
            put_cfg(t, col);
            let (a, _) = script();
            let deleted = || rows(t.conn(), "SELECT deleted_at FROM notes")[0][0].clone();
            let hidden = || rows(t.conn(), "SELECT SUM(hidden) FROM cards")[0][0].clone();
            t.tx(|t| {
                t.set_trust(col, &id(0xb2), Some(TRUST_PENDING), 7)?;
                let mut ix = Index::new(t, col);
                for s in &a[..8] {
                    land(t, &mut ix, col, 0xa1, s);
                }
                let del = set(EntKind::Note, note(), "deleted", json!(900));
                land(t, &mut ix, col, 0xb2, &(1, 900, vec![(0xa1, 8)], del));
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!((deleted(), hidden()), ("∅".to_owned(), "0".to_owned()));
            assert_rebuild_is_identity(t, col);
            t.tx(|t| {
                t.set_trust(col, &id(0xb2), None, 0)?;
                let mut ix = Index::new(t, col);
                ix.trust_changed();
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!((deleted(), hidden()), ("900".to_owned(), "2".to_owned()));
            assert_rebuild_is_identity(t, col);
            // 没见过这条删除的内容改动：删除被扣住，笔记照常显示。
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let late = set(EntKind::Note, note(), &field(), json!("鳥"));
                land(t, &mut ix, col, 0xc3, &(1, 950, vec![(0xa1, 6)], late));
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!((deleted(), hidden()), ("∅".to_owned(), "0".to_owned()));
            assert_rebuild_is_identity(t, col);
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let deps = [(0xb2, 1), (0xc3, 1)];
                let purge = Body4::Purge {
                    kind: EntKind::Note,
                    entity: note(),
                };
                native(t, &mut ix, col, &op(0xa1, 9, 990, &deps, &purge));
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!(
                rows(t.conn(), "SELECT sort_field, tags_json FROM notes"),
                strs(&[["", "[]"]])
            );
            assert_rebuild_is_identity(t, col);
        });
    }

    /// BUG-5881：两台设备并发改同一字段（字段冲突待裁决），之后一台看过对方的修改再删掉笔记——删除不与任何修改并发，
    /// 已删的笔记不再待裁决（遗留的字段冲突此刻没有要决定的事）；恢复后字段冲突照旧待裁决。每一步增量 == 整层重建。
    #[test]
    fn deleted_note_with_field_conflict_is_not_pending_until_restored() {
        with(|t, col| {
            put_cfg(t, col);
            let (a, b) = script();
            let state = || rows(t.conn(), "SELECT pending_decision, deleted_at FROM notes");
            let step = |dev: u8, s: &Step| {
                t.tx(|t| {
                    let mut ix = Index::new(t, col);
                    land(t, &mut ix, col, dev, s);
                    ix.settle()?;
                    Ok(())
                })
                .unwrap();
            };
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a[..7] {
                    land(t, &mut ix, col, 0xa1, s);
                }
                land(t, &mut ix, col, 0xb2, &b[0]);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!(state(), strs(&[["1", "∅"]]), "字段冲突待裁决");
            let del = set(EntKind::Note, note(), "deleted", json!(900));
            step(0xa1, &(8, 900, vec![(0xb2, 1)], del));
            assert_eq!(state(), strs(&[["0", "900"]]), "删除之后不待裁决");
            assert_rebuild_is_identity(t, col);
            let restore = set(EntKind::Note, note(), "deleted", Value::Null);
            step(0xa1, &(9, 950, vec![(0xb2, 1)], restore));
            assert_eq!(state(), strs(&[["1", "∅"]]), "恢复后字段冲突照旧待裁决");
            assert_rebuild_is_identity(t, col);
            // 对照：没见过 b2 那条修改的删除与它并发——新代把它扣住（冲突中心「扣住的删除」，`weigh.rs`），不生效：
            // 笔记照常显示，字段冲突照旧待裁决。「已删 + 与删除并发」只剩带旧戳的修改（迁移来的旧记录不参与扣住）。
            let blind = set(EntKind::Note, note(), "deleted", json!(1000));
            step(0xc3, &(1, 1000, vec![(0xa1, 7)], blind));
            assert_eq!(state(), strs(&[["1", "∅"]]));
            assert_rebuild_is_identity(t, col);
        });
    }

    /// BUG-5881 的就地升级（[super::InPlaceStep::DeletedPending]）：按 7 物化的库里，带遗留字段冲突的已删笔记标着待裁决；
    /// 开库的 `cache_config_set` 不整层重建，只重算这类行，回包 `changed`，结果与整层重建逐行相同；再开什么都不做。
    #[test]
    fn deleted_note_with_field_conflict_is_rechecked_in_place_on_open() {
        use super::{CACHE_RULES, RULES_KEY};
        use crate::store::gen4::dispatch::cache_config_set;
        use crate::store::gen4::schema::sql;
        with(|t, col| {
            put_cfg(t, col);
            let (a, b) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a[..7] {
                    land(t, &mut ix, col, 0xa1, s);
                }
                land(t, &mut ix, col, 0xb2, &b[0]);
                let del = set(EntKind::Note, note(), "deleted", json!(900));
                land(t, &mut ix, col, 0xa1, &(8, 900, vec![(0xb2, 1)], del));
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let pending = || rows(t.conn(), "SELECT pending_decision FROM notes");
            assert_eq!(pending(), strs(&[["0"]]));
            let gen = || rows(t.conn(), "SELECT gen FROM cache_gen")[0][0].clone();
            let before = gen();
            // 按 7 物化的样子：旧判据把它标成待裁决。
            t.tx(|t| {
                t.conn()
                    .execute(
                        "UPDATE notes SET pending_decision = 1 WHERE col = ?1",
                        [col],
                    )
                    .map_err(sql)?;
                t.set_derive_cfg(col, RULES_KEY, Some("7"))
            })
            .unwrap();
            let caches = json!({"defaultDeck": id(DECK).text()});
            let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
            assert_eq!(v, json!({"changed": true}), "就地重算、不整层重建");
            assert_eq!(pending(), strs(&[["0"]]));
            assert_eq!(
                t.derive_cfg(col, RULES_KEY).unwrap(),
                Some(CACHE_RULES.to_string())
            );
            assert_ne!(gen(), before, "重算的笔记写进变更记录");
            assert_rebuild_is_identity(t, col);
            let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
            assert_eq!(v, json!({"changed": false}));
            // 没有要重算的行：照样就地记下修订号，`changed` 为假。
            t.tx(|t| t.set_derive_cfg(col, RULES_KEY, Some("7")))
                .unwrap();
            let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
            assert_eq!(v, json!({"changed": false}));
            assert_eq!(
                t.derive_cfg(col, RULES_KEY).unwrap(),
                Some(CACHE_RULES.to_string())
            );
        });
    }

    /// 身份记录不成形的笔记（缺 `noteTypeId`）没有行，别的笔记照常物化，收尾不失败。
    #[test]
    fn a_malformed_note_gets_no_rows_and_does_not_block_the_rest() {
        with(|t, col| {
            put_cfg(t, col);
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a[..7] {
                    land(t, &mut ix, col, 0xa1, s);
                }
                let bad = entity(EntKind::Note, uuid(0x33), json!({"createdAt": 1}));
                land(t, &mut ix, col, 0xb2, &(1, 900, vec![], bad));
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!(
                rows(t.conn(), "SELECT id FROM notes"),
                strs(&[[note().text().as_str()]])
            );
            assert_eq!(rows(t.conn(), "SELECT COUNT(*) FROM cards"), strs(&[["2"]]));
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 没设缓存配置：不物化；设了之后 `rebuild_caches` 只重建这一层，与整份重建相同。
    #[test]
    fn without_a_config_nothing_is_materialized_and_rebuild_caches_fills_it() {
        with(|t, col| {
            let (a, b) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                land(t, &mut ix, col, 0xb2, &b[0]);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            for table in ["notes", "cards", "stats"] {
                assert!(rows(t.conn(), &format!("SELECT * FROM {table}")).is_empty());
            }
            put_cfg(t, col);
            let did = t.tx(|t| Index::new(t, col).rebuild_caches()).unwrap();
            assert_eq!((did.cache_notes, did.cache_cards), (1, 2));
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 笔记类型的名字、CSS、媒体别名表、字段说明不进笔记 / 卡行（协议 3 `note_type_key_affects_caches`）：改它们不把这一类的笔记
    /// 重算（H5 读放大，交接 §26 C5）；改词条字段、模板照样重算这一类。每一步之后增量与重建相同。
    #[test]
    fn note_type_keys_outside_the_rows_do_not_recompute_its_notes() {
        with(|t, col| {
            put_cfg(t, col);
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let nt_key = |k: &str, b: u8| format!("{k}/{}", id(b).text());
            let steps: [(String, Value, u64); 7] = [
                ("name".to_owned(), json!("Renamed"), 0),
                ("css".to_owned(), json!(".card {}"), 0),
                (
                    "mediaAliases".to_owned(),
                    json!([["_mascot.webp", "aaaa.webp"]]),
                    0,
                ),
                (nt_key("fieldDesc", FA), json!("the word"), 0),
                ("termField".to_owned(), json!(id(FA).text()), 1),
                // 判空口径真变了的正面（只多一段文字的正面签名不变、不重算：见
                // `note_type_edits_that_leave_every_row_alone_do_not_recompute_its_notes`）。
                (
                    nt_key("tmplDef", T1),
                    json!({"name": "A2", "ord": 0, "front": "{{#E}}{{E}}{{/E}}!"}),
                    1,
                ),
                ("name".to_owned(), json!("Again"), 0),
            ];
            for (i, (key, value, want)) in steps.iter().enumerate() {
                let i = i as u64;
                let did = t
                    .tx(|t| {
                        let mut ix = Index::new(t, col);
                        let step: Step = (
                            i + 1,
                            900 + i as i64,
                            vec![],
                            set(EntKind::NoteType, uuid(NT), key, value.clone()),
                        );
                        land(t, &mut ix, col, 0xc3, &step);
                        ix.settle()
                    })
                    .unwrap();
                assert_eq!(did.cache_notes, *want, "{key}");
                assert_rebuild_is_identity(t, col);
            }
        });
    }

    /// 这个集合记着的笔记类型签名（[super::TYPE_SIG_PREFIX]）：(键, 值)，按键排序。
    fn type_sigs(t: &Truth<'_>, col: i64) -> Vec<Vec<String>> {
        let mut stmt = t
            .conn()
            .prepare(
                "SELECT key, value FROM derive_cfg WHERE col = ?1 AND key LIKE 'typeSig/%' ORDER BY key",
            )
            .unwrap();
        stmt.query_map([col], |r| Ok(vec![r.get(0)?, r.get(1)?]))
            .unwrap()
            .map(|r| r.unwrap())
            .collect()
    }

    /// 增量收尾后：缓存行与整层重建相同（[assert_rebuild_is_identity]），记着的签名也与重建写下的相同。
    fn assert_rebuild_is_identity_with_sigs(t: &Truth<'_>, col: i64) {
        let before = type_sigs(t, col);
        assert_rebuild_is_identity(t, col);
        assert_eq!(type_sigs(t, col), before, "签名与整层重建写下的不同");
    }

    /// 改笔记类型的一步（设备 c3，seq 从 [seq] 起，每步 +1）：返回这次收尾重算了几条笔记。
    fn nt_step(t: &Truth<'_>, col: i64, seq: u64, key: &str, value: Value) -> u64 {
        nt_batch(t, col, seq, &[], &[(key.to_owned(), value)]).cache_notes
    }

    /// 改笔记类型的一批（设备 c3，seq 从 [seq] 起、每条 +1，见过 [seen]，一次收尾）：返回这次收尾的 [Settled]。
    fn nt_batch(
        t: &Truth<'_>,
        col: i64,
        seq: u64,
        seen: &[(u8, u64)],
        edits: &[(String, Value)],
    ) -> Settled {
        t.tx(|t| {
            let mut ix = Index::new(t, col);
            for (i, (key, value)) in edits.iter().enumerate() {
                let seq = seq + i as u64;
                let step: Step = (
                    seq,
                    900 + seq as i64,
                    seen.to_vec(),
                    set(EntKind::NoteType, uuid(NT), key, value.clone()),
                );
                land(t, &mut ix, col, 0xc3, &step);
            }
            ix.settle()
        })
        .unwrap()
    }

    /// BUG-6145：改笔记类型时签名（`caches.rs` `TypeInfo::cache_signature`）没变就不重算这一类的笔记——加字段、字段改名、
    /// 正面从按名字写换成按 ID 写、只改背面、改浏览副字段都不改任何一行；判空口径真变了的照样重算，包括「模板里按名字
    /// 写着的特殊字段 `{{Deck}}` 被新加的同名空字段盖住、卡变空」这种只看字段 ID 会漏掉的情形。每一步之后增量与
    /// 整层重建逐行相同、签名相同。
    #[test]
    fn note_type_edits_that_leave_every_row_alone_do_not_recompute_its_notes() {
        const FB: u8 = 0x42;
        const FC: u8 = 0x43;
        with(|t, col| {
            put_cfg(t, col);
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!(type_sigs(t, col).len(), 1, "建类型的收尾就记下签名");
            assert_rebuild_is_identity_with_sigs(t, col);
            let fa = id(FA).text();
            let def = |b: u8| format!("fieldDef/{}", id(b).text());
            let tmpl = |b: u8| format!("tmplDef/{}", id(b).text());
            let hidden_t2 = |t: &Truth<'_>| -> i64 {
                t.conn()
                    .query_row(
                        "SELECT hidden FROM cards WHERE col = ?1 AND id = ?2",
                        rusqlite::params![col, super::ref_of(&card(T2).text())],
                        |r| r.get(0),
                    )
                    .unwrap()
            };
            let steps: Vec<(&str, String, Value, u64)> = vec![
                // 按名字写的 `{{E}}` 换成按 ID 写：解析到同一个字段。
                (
                    "front by id",
                    tmpl(T1),
                    json!({"name": "A", "ord": 0, "front": format!("{{{{fld:{fa}}}}}")}),
                    0,
                ),
                (
                    "front by id (T2)",
                    tmpl(T2),
                    json!({"name": "B", "ord": 1, "front": format!("{{{{fld:{fa}}}}}")}),
                    0,
                ),
                ("add field", def(FB), json!({"name": "Extra", "ord": 1}), 0),
                (
                    "rename new field",
                    def(FB),
                    json!({"name": "Extra2", "ord": 1}),
                    0,
                ),
                // 两个模板都按 ID 引用它：改名不改解析结果。
                (
                    "rename referenced field",
                    def(FA),
                    json!({"name": "Zz", "ord": 0}),
                    0,
                ),
                (
                    "back only",
                    tmpl(T1),
                    json!({"name": "A", "ord": 0, "front": format!("{{{{fld:{fa}}}}}"), "back": "<hr>{{Extra2}}"}),
                    0,
                ),
                (
                    "browse fields",
                    "browseFields".to_owned(),
                    json!([id(FB).text()]),
                    0,
                ),
                // 特殊字段 `Deck` 缺省非空：T2 不空。
                (
                    "front special name",
                    tmpl(T2),
                    json!({"name": "B", "ord": 1, "front": "{{Deck}}"}),
                    1,
                ),
                // 加一个叫 `Deck` 的字段（笔记里没有值）：盖住特殊字段，T2 变空、隐藏。
                (
                    "field shadows special name",
                    def(FC),
                    json!({"name": "Deck", "ord": 2}),
                    1,
                ),
                // 首字段（查重规范形）与生效的排序字段换成 Extra2：只重算笔记行的这几列（见
                // `note_type_edits_that_change_only_note_columns_skip_cards_replay_and_stats`）。
                (
                    "first field changes",
                    def(FA),
                    json!({"name": "Zz", "ord": 5}),
                    1,
                ),
                // 首字段换成 `Deck`：笔记里两个字段都没有值，查重规范形与排序字段都还是空串，一行不改。
                (
                    "delete first field",
                    def(FB),
                    json!({"name": "Extra2", "ord": 1, "deleted": true}),
                    0,
                ),
            ];
            for (i, (label, key, value, want)) in steps.into_iter().enumerate() {
                let before_t2 = hidden_t2(t);
                assert_eq!(nt_step(t, col, i as u64 + 1, &key, value), want, "{label}");
                assert_rebuild_is_identity_with_sigs(t, col);
                if label == "field shadows special name" {
                    assert_eq!(before_t2, 0, "{label}: 之前不空");
                    assert_eq!(hidden_t2(t), 1, "{label}: 之后变空");
                }
            }
        });
    }

    /// BUG-6145：只改了笔记部分签名的编辑（改排序字段、给按名字认出的单词字段改名、调序换了首字段）只重算笔记行里由
    /// 类型派生的列（`term_key` / `reading_key` / `sort_field` / `dupe_norm`）：只写变了的行、只记这些笔记进变更记录，
    /// 不写卡行、不重放、不重算统计，`updated_at` 不动。卡部分变了的（正面判空口径、词频序字段、删除类型，以及与笔记
    /// 部分同一批变的）照样整类重算。每一步之后增量与整层重建逐行相同、签名相同。
    #[test]
    fn note_type_edits_that_change_only_note_columns_skip_cards_replay_and_stats() {
        const FB: u8 = 0x42;
        with(|t, col| {
            put_cfg(t, col);
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let (fa, fb) = (id(FA).text(), id(FB).text());
            let def = |b: u8| format!("fieldDef/{}", id(b).text());
            let tmpl = |b: u8| format!("tmplDef/{}", id(b).text());
            let note_cols = |t: &Truth<'_>| -> Vec<Vec<String>> {
                rows(
                    t.conn(),
                    "SELECT term_key, reading_key, sort_field, dupe_norm, updated_at FROM notes",
                )
            };
            // 最新一代变更记录里的笔记数（`cache_gen.gen` 那一代；只数笔记：键里嵌着新 ID 的写入会把那个 ID 也记进去）。
            let logged = |t: &Truth<'_>| -> String {
                rows(
                    t.conn(),
                    "SELECT COUNT(*) FROM cache_log l WHERE l.gen = (SELECT gen FROM cache_gen) \
                     AND EXISTS (SELECT 1 FROM notes n WHERE n.id = l.note)",
                )[0][0]
                    .clone()
            };
            #[derive(Debug, PartialEq)]
            enum Want {
                /// 只重算笔记行的这几列：改了几行（卡行 / 统计行 0）。
                Keys(u64),
                /// 整类重算：笔记行、卡行、统计行都重写。
                Full,
            }
            let s = |v: &str| v.to_owned();
            let by_id = format!("{{{{fld:{fa}}}}}");
            let steps: Vec<(&str, Vec<(String, Value)>, Want)> = vec![
                // 正面按 ID 引用（编辑器存的样子）：之后给字段改名不改判空口径。
                (
                    "fronts by id",
                    vec![
                        (tmpl(T1), json!({"name": "A", "ord": 0, "front": by_id})),
                        (tmpl(T2), json!({"name": "B", "ord": 1, "front": by_id})),
                    ],
                    Want::Keys(0),
                ),
                // 不改行的加字段（`Extra`，笔记里没有值）。
                (
                    "add field",
                    vec![(def(FB), json!({"name": "Extra", "ord": 1}))],
                    Want::Keys(0),
                ),
                (
                    "sort field",
                    vec![(s("sortField"), json!(fb))],
                    Want::Keys(1),
                ),
                (
                    "sort field back",
                    vec![(s("sortField"), json!(fa))],
                    Want::Keys(1),
                ),
                // 指向不存在的字段：生效值回落到首字段（还是 `E`），签名按生效值比，什么都不做。
                (
                    "sort field to a missing field",
                    vec![(s("sortField"), json!(id(0x4f).text()))],
                    Want::Keys(0),
                ),
                // 从 Anki 导入的类型没显式设单词字段：改名成 `Word` 按名字认出它，`term_key` 变了（BUG-5943）。
                (
                    "rename to a detected word field",
                    vec![(def(FA), json!({"name": "Word", "ord": 0}))],
                    Want::Keys(1),
                ),
                // `Extra` 调到前面：首字段（查重规范形）与生效的排序字段换了。
                (
                    "first field changes",
                    vec![(def(FA), json!({"name": "Word", "ord": 2}))],
                    Want::Keys(1),
                ),
                // 正面判空口径变了（`Extra` 空：T1 变空、隐藏）。
                (
                    "template front",
                    vec![(
                        tmpl(T1),
                        json!({"name": "A", "ord": 0, "front": "{{#Extra}}{{Word}}{{/Extra}}"}),
                    )],
                    Want::Full,
                ),
                // 词频序字段进卡行的 `freq_rank`。
                ("freq field", vec![(s("freqField"), json!(fa))], Want::Full),
                // 同一批里笔记部分与卡部分都变：整类重算一次就都对了。
                (
                    "note and card parts in one batch",
                    vec![
                        (s("sortField"), json!(fa)),
                        (
                            tmpl(T1),
                            json!({"name": "A", "ord": 0, "front": "{{Word}}"}),
                        ),
                    ],
                    Want::Full,
                ),
                ("delete type", vec![(s("deleted"), json!(950))], Want::Full),
            ];
            let mut seq = 1;
            for (label, edits, want) in steps {
                let before = note_cols(t);
                let gen_before = rows(t.conn(), "SELECT gen FROM cache_gen");
                let n = edits.len() as u64;
                // 见过 a1 的全部写入：删除不与它们并发、不被扣住。
                let did = nt_batch(t, col, seq, &[(0xa1, 10)], &edits);
                seq += n;
                match want {
                    Want::Keys(changed) => {
                        assert_eq!(did.cache_notes, changed, "{label}: 改了的笔记行");
                        assert_eq!(did.cache_cards, 0, "{label}: 不写卡行");
                        assert_eq!(did.cache_stats, 0, "{label}: 不重算统计");
                        let after = note_cols(t);
                        assert_eq!(after[0][4], before[0][4], "{label}: updated_at 不动");
                        if changed == 0 {
                            assert_eq!(after, before, "{label}");
                            if rows(t.conn(), "SELECT gen FROM cache_gen") != gen_before {
                                assert_eq!(logged(t), "0", "{label}: 没改行就不记这条笔记");
                            }
                        } else {
                            assert_ne!(after, before, "{label}");
                            assert_eq!(logged(t), changed.to_string(), "{label}: 只记改了的笔记");
                        }
                    }
                    Want::Full => {
                        assert_eq!(did.cache_notes, 1, "{label}: 整类重算");
                        assert!(did.cache_cards > 0, "{label}: 卡行重写 {did:?}");
                        assert!(did.cache_stats > 0, "{label}: 统计行重算 {did:?}");
                    }
                }
                assert_rebuild_is_identity_with_sigs(t, col);
            }
            assert_eq!(
                rows(t.conn(), "SELECT COUNT(*) FROM cards WHERE hidden = 0")[0][0],
                "0",
                "删了类型：卡全部隐藏"
            );
            assert_note_keys_refresh_restores(t, col);
        });
    }

    /// 只写标志键（牌组、暂停、搁置、旗标、新卡位置）只改卡行里那几列：不重算笔记、不重放、不重写统计行，标志沿血统传到
    /// 继承的卡；同一批里还有作答的照样整张重算。每一步之后与整层重建逐行相同。
    #[test]
    fn card_flag_edits_rewrite_only_the_flag_columns() {
        with(|t, col| {
            put_cfg(t, col);
            let (a, b) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                for s in &b {
                    land(t, &mut ix, col, 0xb2, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let c1 = || Key::Uuid(crate::sync2::id::Id::parse(&card(T1).text()).unwrap());
            let gen = |t: &Truth<'_>| rows(t.conn(), "SELECT gen FROM cache_gen")[0][0].clone();
            let logged = |t: &Truth<'_>| {
                rows(
                    t.conn(),
                    "SELECT COUNT(*) FROM cache_log WHERE gen = (SELECT gen FROM cache_gen)",
                )[0][0]
                    .clone()
            };
            let mut seq = 0;
            let mut batch = |bodies: Vec<Body4>| -> Settled {
                t.tx(|t| {
                    let mut ix = Index::new(t, col);
                    for b in bodies {
                        seq += 1;
                        land(
                            t,
                            &mut ix,
                            col,
                            0xc3,
                            &(seq, T0 + DAY + seq as i64, vec![], b),
                        );
                    }
                    ix.settle()
                })
                .unwrap()
            };
            // 第二张卡继承第一张：改第一张的标志，两行都变。
            for (key, value, col_name, shown) in [
                ("suspended", json!(true), "suspended", "1"),
                ("flag", json!(3), "flag", "3"),
                ("buried", json!(19_700), "buried_until_day", "19700"),
                ("newPos", json!(42), "new_position", "42"),
            ] {
                let before = gen(t);
                let did = batch(vec![set(EntKind::Card, c1(), key, value.clone())]);
                assert_eq!(
                    (did.cache_notes, did.cache_cards, did.cache_stats),
                    (0, 2, 0),
                    "{key}: {did:?}"
                );
                assert_eq!(
                    rows(t.conn(), &format!("SELECT DISTINCT {col_name} FROM cards")),
                    strs(&[[shown]]),
                    "{key}"
                );
                assert_ne!(gen(t), before, "{key}: the browse session hears of it");
                assert_eq!(logged(t), "1", "{key}: one note");
                assert_rebuild_is_identity(t, col);
                // 同值再写一次：没有行变，什么都不写。
                let did = batch(vec![set(EntKind::Card, c1(), key, value)]);
                assert_eq!((did.cache_cards, did.cache_stats), (0, 0), "{key} again");
                assert_rebuild_is_identity(t, col);
            }
            let did = batch(vec![
                set(EntKind::Card, c1(), "flag", json!(5)),
                log(0x95, T1, T0 + DAY, 3, "review", 1),
            ]);
            assert!(did.cache_stats > 0, "a review replays: {did:?}");
            assert_eq!(
                rows(t.conn(), "SELECT DISTINCT flag FROM cards"),
                strs(&[["5"]])
            );
            assert_rebuild_is_identity(t, col);
        });
    }

    /// BUG-6145：记着的签名认不出时（别的修订号、旧格式、不成形）一律整类重算，不按笔记部分收窄。
    #[test]
    fn unreadable_type_signatures_take_the_full_pass() {
        use super::{CACHE_RULES, SigChange, type_sig_change};
        use crate::store::caches::CacheSignature;
        let sig = CacheSignature {
            note: json!({"sort": "a"}),
            cards: json!({"cards": []}),
        };
        let stored = |note: Value, cards: Value| -> String {
            format!("{CACHE_RULES}:{}", json!({"note": note, "cards": cards}))
        };
        assert_eq!(
            type_sig_change(Some(&stored(sig.note.clone(), sig.cards.clone())), &sig),
            SigChange::Same
        );
        assert_eq!(
            type_sig_change(Some(&stored(json!({"sort": "b"}), sig.cards.clone())), &sig),
            SigChange::NoteKeys
        );
        assert_eq!(
            type_sig_change(Some(&stored(sig.note.clone(), json!({"cards": [1]}))), &sig),
            SigChange::Cards
        );
        let same_body = json!({"note": sig.note, "cards": sig.cards}).to_string();
        for bad in [
            None,
            Some(format!("{}:{same_body}", CACHE_RULES - 1)),
            Some(format!("{CACHE_RULES}:{{\"cloze\":false,\"sort\":\"a\"}}")),
            Some(format!("{CACHE_RULES}:{{\"note\":{{\"sort\":\"a\"}}}}")),
            Some(format!("{CACHE_RULES}:not json")),
            Some(same_body),
        ] {
            assert_eq!(
                type_sig_change(bad.as_deref(), &sig),
                SigChange::Cards,
                "{bad:?}"
            );
        }
    }

    /// BUG-6145：签名缺了（升级前的库、或换绑丢了）= 不知道，照旧整类重算再记下；下一次同样不改行的编辑就不重算了。
    /// 签名对不上的（例如被旧版本改过类型、没更新签名）同样整类重算、改写成对的。
    #[test]
    fn missing_or_stale_type_signatures_fall_back_to_recomputing_the_type() {
        with(|t, col| {
            put_cfg(t, col);
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let sigs = type_sigs(t, col);
            let key = sigs[0][0].clone();
            let def = |n: &str| {
                (
                    format!("fieldDef/{}", id(0x42).text()),
                    json!({"name": n, "ord": 1}),
                )
            };
            t.tx(|t| t.set_derive_cfg(col, &key, None)).unwrap();
            let (k, v) = def("Extra");
            assert_eq!(nt_step(t, col, 1, &k, v), 1, "缺签名：整类重算");
            assert_rebuild_is_identity_with_sigs(t, col);
            let (k, v) = def("Extra2");
            assert_eq!(nt_step(t, col, 2, &k, v), 0, "补上签名之后不重算");
            t.tx(|t| t.set_derive_cfg(col, &key, Some("9:stale")))
                .unwrap();
            let (k, v) = def("Extra3");
            assert_eq!(nt_step(t, col, 3, &k, v), 1, "对不上的签名：整类重算");
            assert_rebuild_is_identity_with_sigs(t, col);
        });
    }

    /// BUG-6222：就地升级 [super::InPlaceStep::StatOwners] 只挑含有向环或卡数超过血统上限的连通分量；无环的链、
    /// 刚好 [crate::registers::LINEAGE_MAX] 张的链、自环都不挑。
    #[test]
    fn stat_owner_suspects_are_cyclic_or_possibly_truncated_components() {
        use super::{ref_of, stat_owner_suspects};
        use crate::registers::LINEAGE_MAX;
        let r = |s: &str| ref_of(s);
        let chain = |prefix: &str, n: usize| -> Vec<(super::Ref, super::Ref)> {
            (1..n)
                .map(|i| {
                    (
                        ref_of(&format!("{prefix}{i:04}")),
                        ref_of(&format!("{prefix}{:04}", i - 1)),
                    )
                })
                .collect()
        };
        let texts = |xs: std::collections::BTreeSet<super::Ref>| -> Vec<String> {
            xs.iter().map(super::Ref::text).collect()
        };
        // 环 A ↔ C 带一条挂在环下游的 D（D 继承 C）：整个分量都挑；无环的 X ← Y ← Z、自环 S 不挑。
        let mut edges = vec![
            (r("A"), r("C")),
            (r("C"), r("A")),
            (r("D"), r("C")),
            (r("Y"), r("X")),
            (r("Z"), r("Y")),
            (r("Z"), r("X")),
            (r("S"), r("S")),
        ];
        edges.extend(chain("full", LINEAGE_MAX));
        assert_eq!(texts(stat_owner_suspects(&edges)), ["A", "C", "D"]);
        // 比血统上限多一张的链：最后一张的血统截短，整个分量都挑。
        edges.extend(chain("long", LINEAGE_MAX + 1));
        let got = stat_owner_suspects(&edges);
        assert_eq!(got.len(), 3 + LINEAGE_MAX + 1);
        assert!(got.iter().all(|c| !c.text().starts_with("full")));
    }

    /// BUG-6222：按 `CACHE_RULES` 11 物化的库里，两张不可见卡经历史链接成环时互选归属，同一条日志进了两个组、跨组
    /// 去重把赢家也删掉，这类统计行缺失。开库的 `cache_config_set` 不整层重建，走就地升级 `InPlaceStep::StatOwners`
    /// 只重算含环的分量：缺的行补回、与整层重建逐行相同，修订号记成当前；无环的分量不在重算之列。
    #[test]
    fn history_cycle_stats_are_recomputed_in_place_from_rules_11() {
        history_cycle_stats_recomputed_in_place_from(11);
    }

    /// 同上，按 `CACHE_RULES` 10 物化的库：就地升级依次走 `InPlaceStep::LookupFill`（11）与 `StatOwners`（12），
    /// 结果同样与整层重建逐行相同。
    #[test]
    fn history_cycle_stats_are_recomputed_in_place_from_rules_10_through_both_steps() {
        assert_eq!(
            super::in_place_path(10),
            Some(vec![
                super::InPlaceStep::LookupFill,
                super::InPlaceStep::StatOwners,
                super::InPlaceStep::NoteLanguages,
                super::InPlaceStep::MistypedValues
            ])
        );
        history_cycle_stats_recomputed_in_place_from(10);
    }

    /// `history_cycle_stats_are_recomputed_in_place_from_rules_11` 的主体：造环上统计行缺失、记成修订 `from` 的库，
    /// 开库就地升级到当前。
    fn history_cycle_stats_recomputed_in_place_from(from: i64) {
        use super::{CACHE_RULES, RULES_KEY, stat_owner_suspects};
        use crate::store::gen4::dispatch::cache_config_set;
        use crate::store::gen4::schema::sql;
        let d = fresh("g4cycle");
        let deck = default_deck_id(P);
        let mut events = vec![deck_entity(&deck)];
        // 环：A ↔ C、B ↔ C，三张都不属于任何笔记（不可见）；无环的链：X ← Y。
        for (from, to) in [("A", "C"), ("C", "A"), ("B", "C"), ("C", "B"), ("X", "Y")] {
            events.push(edit(
                "card",
                to,
                &format!("historyFrom/{from}"),
                json!(true),
            ));
        }
        d.apply(T0, events);
        let rid = T0 - 100 * DAY;
        d.apply(
            T0 + 1,
            (1..=5)
                .map(|i| anki_review(&format!("cyc-{i}"), "B", rid + i * DAY))
                .chain([anki_review("chain-1", "X", rid - DAY)])
                .collect(),
        );
        let (conn, diff) = imported(&d);
        assert!(diff.is_empty(), "{diff:?}");
        let t = Truth::new(&conn);
        let col = t.binding_of(P).unwrap().unwrap().col;
        let caches: Value =
            serde_json::from_str(&t.derive_cfg(col, CFG_KEY).unwrap().unwrap()).unwrap();
        let stats = || rows(&conn, "SELECT at, log, card FROM stats ORDER BY at, log");
        let want = stats();
        assert_eq!(want.len(), 6, "环上五条、链上一条，各投影一次：{want:?}");
        let suspects = t
            .tx(|t| {
                let ix = Index::new(t, col);
                let cyc = ["A", "B", "C"]
                    .iter()
                    .map(|c| ix.canon_text(c))
                    .collect::<Result<std::collections::BTreeSet<String>, String>>()?;
                let got: std::collections::BTreeSet<String> =
                    stat_owner_suspects(&ix.history_edges()?)
                        .iter()
                        .map(Ref::text)
                        .collect();
                Ok((got, cyc))
            })
            .unwrap();
        assert_eq!(suspects.0, suspects.1, "只挑环所在的分量");
        // 按 [from] 物化的样子：环上五条日志连赢家一起被去重删掉。
        t.tx(|t| {
            t.conn()
                .execute(
                    "DELETE FROM stats WHERE col = ?1 AND at >= ?2",
                    rusqlite::params![col, rid],
                )
                .map_err(sql)?;
            t.set_derive_cfg(col, RULES_KEY, Some(&from.to_string()))
        })
        .unwrap();
        assert_eq!(stats().len(), 1);
        let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
        assert_eq!(v, json!({"changed": true}), "就地重算、不整层重建");
        assert_eq!(stats(), want);
        assert_eq!(
            t.derive_cfg(col, RULES_KEY).unwrap(),
            Some(CACHE_RULES.to_string())
        );
        assert_rebuild_is_identity(&t, col);
        assert_eq!(stats(), want, "就地升级 == 整层重建");
        let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
        assert_eq!(v, json!({"changed": false}));
    }

    /// BUG-6145：按 `CACHE_RULES` 9 物化的库（没有签名）开库时走就地升级 `InPlaceStep::TypeSignatures`：只写签名、
    /// 缓存行一行不动（`changed: false`），写下的签名与整层重建相同；之后不改行的编辑不重算。
    #[test]
    fn type_signatures_are_written_in_place_from_rules_9() {
        use super::{CACHE_RULES, CLEAR_TYPE_SIGS_SQL, RULES_KEY};
        use crate::store::gen4::dispatch::cache_config_set;
        with(|t, col| {
            put_cfg(t, col);
            let caches: Value =
                serde_json::from_str(&t.derive_cfg(col, CFG_KEY).unwrap().unwrap()).unwrap();
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let want = type_sigs(t, col);
            assert_eq!(want.len(), 1);
            let notes = rows(t.conn(), "SELECT * FROM notes");
            // 旧查词分支同样记作 10，却还没有签名。两条升级路径都应刷新签名。
            for previous in ["9", "10"] {
                t.tx(|t| {
                    t.conn().execute(CLEAR_TYPE_SIGS_SQL, [col]).unwrap();
                    t.set_derive_cfg(col, RULES_KEY, Some(previous))
                })
                .unwrap();
                let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
                assert_eq!(v, json!({"changed": false}));
                assert_eq!(
                    t.derive_cfg(col, RULES_KEY).unwrap(),
                    Some(CACHE_RULES.to_string())
                );
                assert_eq!(type_sigs(t, col), want);
                assert_eq!(rows(t.conn(), "SELECT * FROM notes"), notes);
                assert_rebuild_is_identity_with_sigs(t, col);
            }
            let k = format!("fieldDef/{}", id(0x42).text());
            assert_eq!(
                nt_step(t, col, 1, &k, json!({"name": "Extra", "ord": 1})),
                0
            );
        });
    }

    /// BUG-6145：换绑空集合时带过去的派生层配置（`identity.rs` `DERIVE_CFG_OF_SQL`）不含笔记类型签名。
    #[test]
    fn rebinding_does_not_carry_type_signatures() {
        use crate::store::gen4::identity::DERIVE_CFG_OF_SQL;
        with(|t, col| {
            put_cfg(t, col);
            t.tx(|t| {
                t.set_derive_cfg(col, "typeSig/x", Some("10:{}"))?;
                t.set_derive_cfg(col, "typeSigs", Some("kept"))
            })
            .unwrap();
            let mut stmt = t.conn().prepare(DERIVE_CFG_OF_SQL).unwrap();
            let keys: Vec<String> = stmt
                .query_map([col], |r| r.get(0))
                .unwrap()
                .map(|r| r.unwrap())
                .collect();
            assert!(keys.contains(&CFG_KEY.to_owned()), "{keys:?}");
            assert!(keys.contains(&"typeSigs".to_owned()), "{keys:?}");
            assert!(!keys.iter().any(|k| k.starts_with("typeSig/")), "{keys:?}");
        });
    }

    /// BUG-6473：别的设备同步来的类型不对的值（笔记类型、笔记、卡片标志）按没写过收尾，笔记与卡照常在；按
    /// `CACHE_RULES` 13 物化的库（坏笔记没有行、坏类型的笔记没有卡）开库时就地补上，与整层重建相同。
    #[test]
    fn mistyped_values_from_a_peer_read_as_unset_and_old_rows_are_refreshed_in_place() {
        use super::{CACHE_RULES, RULES_KEY};
        use crate::store::gen4::dispatch::cache_config_set;
        with(|t, col| {
            put_cfg(t, col);
            let caches: Value =
                serde_json::from_str(&t.derive_cfg(col, CFG_KEY).unwrap().unwrap()).unwrap();
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let view = || {
                (
                    rows(
                        t.conn(),
                        "SELECT id, note_type_id, deck_id, sort_field, dupe_norm FROM notes",
                    ),
                    rows(
                        t.conn(),
                        "SELECT id, template_id, hidden, flag, buried_until_day, deck_id FROM cards ORDER BY id",
                    ),
                )
            };
            let want = view();
            assert_eq!((want.0.len(), want.1.len()), (1, 2));
            let open = |changed: bool| {
                t.tx(|t| t.set_derive_cfg(col, RULES_KEY, Some("13")))
                    .unwrap();
                let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
                assert_eq!(v, json!({"changed": changed}));
                assert_eq!(view(), want);
                assert_eq!(
                    t.derive_cfg(col, RULES_KEY).unwrap(),
                    Some(CACHE_RULES.to_string())
                );
                assert_rebuild_is_identity_with_sigs(t, col);
            };
            open(false);

            let bad = [
                set(EntKind::Card, card(T1), "flag", json!("red")),
                set(EntKind::Card, card(T1), "buried", json!("1")),
                set(EntKind::Card, card(T2), "deck", json!(7)),
                set(EntKind::NoteType, uuid(NT), "termField", json!(1)),
                set(EntKind::Note, note(), "deck", json!(7)),
            ];
            for (i, body) in bad.into_iter().enumerate() {
                let seq = i as u64 + 1;
                t.tx(|t| {
                    let mut ix = Index::new(t, col);
                    land(
                        t,
                        &mut ix,
                        col,
                        0xc3,
                        &(seq, 900 + seq as i64, vec![], body),
                    );
                    ix.settle()
                })
                .unwrap();
                assert_eq!(view(), want, "op {seq}");
            }
            assert_rebuild_is_identity_with_sigs(t, col);

            // 按 13 物化的样子：坏类型的笔记没有应有的卡（已有的行标成隐藏），坏笔记没有行。
            for old in [
                "UPDATE cards SET hidden = 1 WHERE col = ?1",
                "DELETE FROM notes WHERE col = ?1",
            ] {
                t.tx(|t| Ok(t.conn().execute(old, [col]).unwrap())).unwrap();
                open(true);
            }
        });
    }

    /// BUG-5943：按 `CACHE_RULES` 8 物化的库里，单词字段按名字认的笔记类型（从 Anki 导入、没设单词字段）的笔记
    /// `term_key` 是空的。开库的 `cache_config_set` 不整层重建，走就地升级 `InPlaceStep::WordField` 只重算笔记行的词条键——补完与整层
    /// 重建相同，修订号记成当前；没有这类笔记类型时什么都不改（`changed: false`）。
    #[test]
    fn detected_word_field_types_are_refreshed_in_place() {
        use super::{CACHE_RULES, RULES_KEY};
        use crate::store::gen4::dispatch::cache_config_set;

        let terms = |t: &Truth<'_>, col: i64| -> Vec<String> {
            let mut stmt = t
                .conn()
                .prepare("SELECT term_key FROM notes WHERE col = ?1 ORDER BY id")
                .unwrap();
            stmt.query_map([col], |r| r.get::<_, String>(0))
                .unwrap()
                .map(|r| r.unwrap())
                .collect()
        };
        // 退回 8 的样子：修订号 8，`term_key` 全空（8 不按名字认）。
        let back_to_8 = |t: &Truth<'_>, col: i64| {
            t.tx(|t| {
                t.conn()
                    .execute("UPDATE notes SET term_key = '' WHERE col = ?1", [col])
                    .unwrap();
                t.set_derive_cfg(col, RULES_KEY, Some("8"))
            })
            .unwrap();
        };
        with(|t, col| {
            put_cfg(t, col);
            let caches: Value =
                serde_json::from_str(&t.derive_cfg(col, CFG_KEY).unwrap().unwrap()).unwrap();
            let (a, _) = script();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                for s in &a {
                    land(t, &mut ix, col, 0xa1, s);
                }
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            // 字段叫 `E`：认不出单词字段，8 与 9 的笔记行相同，什么都不改。
            assert_eq!(terms(t, col), vec![String::new()]);
            back_to_8(t, col);
            let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
            assert_eq!(v, json!({"changed": false}));
            assert_eq!(
                t.derive_cfg(col, RULES_KEY).unwrap(),
                Some(CACHE_RULES.to_string())
            );

            // 字段改名成 `Word`（Anki 导入的笔记类型常见的样子）：按 9 认出单词字段。
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let step: Step = (
                    1,
                    900,
                    vec![],
                    set(
                        EntKind::NoteType,
                        uuid(NT),
                        &format!("fieldDef/{}", id(FA).text()),
                        json!({"name": "Word", "ord": 0}),
                    ),
                );
                land(t, &mut ix, col, 0xc3, &step);
                ix.settle()
            })
            .unwrap();
            let want = terms(t, col);
            assert_ne!(want, vec![String::new()], "按名字认出单词字段");
            assert_rebuild_is_identity(t, col);

            back_to_8(t, col);
            assert_eq!(terms(t, col), vec![String::new()]);
            let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
            assert_eq!(v["changed"], json!(true), "{v}");
            assert_eq!(v.get("rwkvLastFill"), None, "从 8 升不回填 rwkv_last");
            assert_eq!(terms(t, col), want, "就地补上 term_key");
            assert_eq!(
                t.derive_cfg(col, RULES_KEY).unwrap(),
                Some(CACHE_RULES.to_string())
            );
            assert_rebuild_is_identity(t, col);
            // 补完再开：什么都不做。
            let v = t.tx(|t| cache_config_set(t, col, &caches)).unwrap();
            assert_eq!(v, json!({"changed": false}));
        });
    }

    // ---------------------------------------------------------------- 按规范 ID 物化（G9-2）

    const U1: &str = "0192f0aa-0000-7000-8000-00000000000a";
    const U2: &str = "0192f0aa-0000-7000-8000-00000000000b";
    const ANKI_NT: i64 = 1_700_000_000_001;

    /// 同一条笔记（guid `g`）在两个盐下各一份：两份的笔记类型、字段、模板、笔记、卡都带盐，规范 ID 是不带盐的同一套。
    struct Twin {
        nt: [crate::sync2::id::Id; 2],
        note: [crate::sync2::id::Id; 2],
        card: [Key; 2],
        c_note: String,
        c_card: String,
    }

    fn twin() -> Twin {
        use crate::gen4_ids::rules::{self, CANONICAL};
        let nt = [
            rules::note_type(Some(U1), ANKI_NT),
            rules::note_type(Some(U2), ANKI_NT),
        ];
        let note = [rules::note(Some(U1), "g"), rules::note(Some(U2), "g")];
        let card = |n: &crate::sync2::id::Id, t: &crate::sync2::id::Id| {
            Key::of(&card_of(&n.text(), &rules::template(t, 0).text(), 0))
        };
        let c_nt = rules::note_type(CANONICAL, ANKI_NT);
        let c_note = rules::note(CANONICAL, "g");
        Twin {
            card: [card(&note[0], &nt[0]), card(&note[1], &nt[1])],
            nt,
            note,
            c_card: card(&c_note, &c_nt).text(),
            c_note: c_note.text(),
        }
    }

    /// 评分 [lid] 落在卡 [card] 上。
    fn log_on(lid: u8, card: &Key, at: i64, reps: i64) -> Body4 {
        let Body4::Log(mut l) = log(lid, T1, at, 3, "review", reps) else {
            unreachable!()
        };
        l.card = card.clone();
        Body4::Log(l)
    }

    /// 两份的定义、内容、标签与评分（不含盐）：第一份标签 `x`、评分 0x91；第二份标签 `y`、见过 0x91 之后评分 0x93。
    fn twin_steps(w: &Twin) -> Vec<Body4> {
        use crate::gen4_ids::rules;
        let mut out = vec![entity(
            EntKind::Deck,
            uuid(DECK),
            json!({"createdAt": 1, "builtin": "default"}),
        )];
        for i in 0..2 {
            let nt = Key::Uuid(w.nt[i]);
            let f = rules::field(&w.nt[i], 0).text();
            let t = rules::template(&w.nt[i], 0).text();
            let n = Key::Uuid(w.note[i]);
            out.push(entity(
                EntKind::NoteType,
                nt.clone(),
                json!({"createdAt": 1, "ntKind": "standard", "ankiNum": ANKI_NT}),
            ));
            out.push(set(
                EntKind::NoteType,
                nt.clone(),
                &format!("fieldDef/{f}"),
                json!({"ankiNum": 0, "name": "E", "ord": 0}),
            ));
            out.push(set(
                EntKind::NoteType,
                nt,
                &format!("tmplDef/{t}"),
                json!({"ankiNum": 0, "name": "A", "ord": 0, "front": "{{E}}"}),
            ));
            out.push(entity(
                EntKind::Note,
                n.clone(),
                json!({"createdAt": 1, "guid": "g", "noteTypeId": w.nt[i].text()}),
            ));
            out.push(set(
                EntKind::Note,
                n.clone(),
                &format!("f/{f}"),
                json!("猫"),
            ));
            out.push(Body4::TagAdd {
                note: n,
                tag: ["x", "y"][i].to_owned(),
            });
        }
        out.push(log_on(0x91, &w.card[0], T0, 1));
        out.push(log_on(0x93, &w.card[1], T0 + DAY, 2));
        out
    }

    fn feed(t: &Truth<'_>, ix: &mut Index<'_, '_>, col: i64, seq0: u64, bodies: &[Body4]) {
        for (i, b) in bodies.iter().enumerate() {
            let seq = seq0 + i as u64;
            native(t, ix, col, &op(0xa1, seq, 100 + seq as i64, &[], b));
        }
    }

    /// 两份合成一个类之后的缓存：一行规范笔记（标签并起来）、一张规范卡（两条评分都算在它名下）、两行统计。
    fn assert_one_canonical_note(conn: &Connection, w: &Twin) {
        let tags: Vec<String> = rows(conn, "SELECT id, tags_json FROM notes")
            .into_iter()
            .map(|r| {
                assert_eq!(r[0], w.c_note);
                r[1].clone()
            })
            .collect();
        assert_eq!(tags.len(), 1, "{tags:?}");
        let mut got: Vec<String> = serde_json::from_str(&tags[0]).unwrap();
        got.sort();
        assert_eq!(got, ["x", "y"]);
        let last = id(0x93).text();
        assert_eq!(
            rows(conn, "SELECT id, note_id, reps, last_log_id FROM cards"),
            strs(&[[w.c_card.as_str(), w.c_note.as_str(), "2", last.as_str()]])
        );
        let (r1, r3) = (id(0x91).text(), id(0x93).text());
        assert_eq!(
            rows(conn, "SELECT log, card FROM stats ORDER BY at"),
            strs(&[
                [r1.as_str(), w.c_card.as_str()],
                [r3.as_str(), w.c_card.as_str()]
            ])
        );
    }

    /// 两个盐下各一份的同一条笔记：缓存层只有规范 ID 的一行笔记、一张卡，两份的标签与评分都归到它名下；逐条维护与整份
    /// 重建相同。
    #[test]
    fn salted_copies_materialize_as_one_canonical_note_and_card() {
        with(|t, col| {
            put_cfg(t, col);
            let w = twin();
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let mut steps = vec![Body4::salts([U1, U2]).unwrap()];
                steps.extend(twin_steps(&w));
                feed(t, &mut ix, col, 1, &steps);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_one_canonical_note(t.conn(), &w);
            assert_rebuild_is_identity(t, col);
        });
    }

    /// BUG-6153：两个盐下同一类型、同一字段，U2 的定义晚于引用它的笔记到达。定义视图没有
    /// 变化，但笔记键 f/<U2 的字段> 从这时起才归到规范字段，必须重算缓存行。
    #[test]
    fn late_salted_field_definition_refreshes_unchanged_type() {
        use crate::gen4_ids::rules;
        with(|t, col| {
            put_cfg(t, col);
            let w = twin();
            let field = |i: usize| rules::field(&w.nt[i], 0).text();
            let def = |i: usize| {
                set(
                    EntKind::NoteType,
                    Key::Uuid(w.nt[i]),
                    &format!("fieldDef/{}", field(i)),
                    json!({"ankiNum": 0, "name": "E", "ord": 0}),
                )
            };
            let mut steps = vec![Body4::salts([U1, U2]).unwrap()];
            for nt in w.nt {
                steps.push(entity(
                    EntKind::NoteType,
                    Key::Uuid(nt),
                    json!({"createdAt": 1, "ntKind": "standard", "ankiNum": ANKI_NT}),
                ));
            }
            steps.extend([
                def(0),
                entity(
                    EntKind::Note,
                    Key::Uuid(w.note[1]),
                    json!({"createdAt": 1, "guid": "g", "noteTypeId": w.nt[1].text()}),
                ),
                set(
                    EntKind::Note,
                    Key::Uuid(w.note[1]),
                    &format!("f/{}", field(1)),
                    json!("猫"),
                ),
            ]);
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 1, &steps);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let sort = || rows(t.conn(), "SELECT sort_field FROM notes");
            assert_eq!(sort(), strs(&[[""]]));
            let sigs = type_sigs(t, col);
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, steps.len() as u64 + 1, &[def(1)]);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!(sigs, type_sigs(t, col));
            assert_eq!(sort(), strs(&[["猫"]]));
            assert_rebuild_is_identity_with_sigs(t, col);
        });
    }

    /// 带盐的内置笔记类型（Lapis）：字段只在宿主缓存配置的代码默认定义里（没有 `fieldDef/` 修改），字段 ID 只嵌在笔记的
    /// `f/<字段>` 键里、从不作为实体出现，别名表里没有它。配置按内置规则归一到规范字段 ID，键里的字段 ID 必须按同一份
    /// 规则归一，笔记行才拿得到字段值（以前键只查别名表、保持带盐 ID，排序字段 / 词条全空，预演对拍报 notes / cards 不同）。
    #[test]
    fn salted_builtin_note_fields_reach_the_canonical_note_row() {
        use crate::gen4_ids::rules;
        with(|t, col| {
            let num = rules::builtin_note_type_anki_num("lapis");
            let nt = rules::note_type(Some(U1), num);
            let f = rules::field(&nt, rules::builtin_field_anki_num("lapis", "Expression")).text();
            let tpl =
                rules::template(&nt, rules::builtin_template_anki_num("lapis", "Card 1")).text();
            let note = rules::note(Some(U1), "g");
            let cfg = json!({
                "defaultDeck": id(DECK).text(),
                "builtins": {"lapis": {"b": {
                    "name": "Lapis", "css": "", "termFieldId": f,
                    "fields": [{"id": f, "name": "Expression", "ord": 0}],
                    "templates": [{"id": tpl, "name": "Card 1", "ord": 0, "front": "{{Expression}}", "back": ""}],
                }, "reading": null}},
            })
            .to_string();
            t.tx(|t| t.set_derive_cfg(col, CFG_KEY, Some(&cfg)))
                .unwrap();
            let steps = vec![
                Body4::salts([U1]).unwrap(),
                entity(
                    EntKind::Deck,
                    uuid(DECK),
                    json!({"createdAt": 1, "builtin": "default"}),
                ),
                entity(
                    EntKind::NoteType,
                    Key::Uuid(nt),
                    json!({"createdAt": 1, "ntKind": "standard", "builtin": "lapis", "ankiNum": num}),
                ),
                entity(
                    EntKind::Note,
                    Key::Uuid(note),
                    json!({"createdAt": 1, "guid": "g", "noteTypeId": nt.text()}),
                ),
                set(
                    EntKind::Note,
                    Key::Uuid(note),
                    &format!("f/{f}"),
                    json!("猫"),
                ),
            ];
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 1, &steps);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!(
                rows(t.conn(), "SELECT id, sort_field FROM notes"),
                strs(&[[rules::note(rules::CANONICAL, "g").text().as_str(), "猫"]])
            );
            assert_rebuild_is_identity(t, col);
            assert_note_keys_refresh_restores(t, col);
        });
    }

    /// 缓存已按原 ID 物化之后盐才到（别名表变了）：原 ID 的行删掉，按规范 ID 重算写回，与盐先到的结果相同、与整份重建
    /// 相同。改别名的批次里写入者没动、变动的 ID 不多，走的是逐个 ID 的就地维护（`refresh_caches`）。
    #[test]
    fn salts_arriving_after_the_caches_move_rows_onto_canonical_ids() {
        with(|t, col| {
            put_cfg(t, col);
            let w = twin();
            let steps = twin_steps(&w);
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 1, &steps);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_eq!(rows(t.conn(), "SELECT COUNT(*) FROM notes")[0][0], "2");
            assert_eq!(rows(t.conn(), "SELECT COUNT(*) FROM cards")[0][0], "2");
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let salts = [Body4::salts([U1, U2]).unwrap()];
                feed(t, &mut ix, col, steps.len() as u64 + 1, &salts);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_one_canonical_note(t.conn(), &w);
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 改别名的批次在 `hold_aliases` 下：缓存不跟着半新半旧的别名表刷，放开后补齐，与整份重建相同。
    #[test]
    fn held_aliases_defer_the_cache_refresh_and_catch_up() {
        with(|t, col| {
            put_cfg(t, col);
            let w = twin();
            let steps = twin_steps(&w);
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 1, &steps);
                ix.settle()?;
                ix.hold_aliases(true);
                let salts = [Body4::salts([U1, U2]).unwrap()];
                feed(t, &mut ix, col, steps.len() as u64 + 1, &salts);
                ix.settle()?;
                ix.hold_aliases(false);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            assert_one_canonical_note(t.conn(), &w);
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 写入者归回发生在一批只碰了别的实体的操作里（证据落在另一条笔记的 `proof` 键上）：按类判的寄存器都可能变，
    /// 缓存层整层重建（`refresh_caches` 的 `writers_moved`）。被测笔记的字段寄存器里 `(merged, 2)` 与 `(v, 1)` HLC
    /// 平手：归回之前原名 `merged-…` < `v`，`v` 那条胜；归回之后 `w1` > `v`，`merged` 那条胜（「三处一起换」）。这条
    /// 笔记不在这一批碰到的实体里，只有整层重建才会更新它的 `sort_field`。
    #[test]
    fn a_writer_moving_back_rebuilds_rows_the_batch_did_not_touch() {
        use crate::gen4_ids::rules;
        use crate::store::gen4::derive::tests::{heritage, stamp};
        with(|t, col| {
            put_cfg(t, col);
            let w = twin();
            let merged = format!("merged-{}~w1", rules::merged_writer_hash(U1, "w1").text());
            let f0 = format!("f/{}", rules::field(&w.nt[0], 0).text());
            let write = |entity: &crate::sync2::id::Id, key: &str, value: &str, s| {
                Body4::Edit(Edit4 {
                    kind: EntKind::Note,
                    entity: Key::Uuid(*entity),
                    key: key.to_owned(),
                    value: format!("\"{value}\""),
                    stamp: Some(s),
                    ..native_edit()
                })
            };
            // 两份笔记都不写原生的字段内容：被测寄存器里只有两条带旧戳的写入。
            let steps: Vec<Body4> = twin_steps(&w)
                .into_iter()
                .filter(|b| !matches!(b, Body4::Edit(e) if e.key.starts_with("f/")))
                .collect();
            let sort_field = |conn: &Connection| -> String {
                rows(
                    conn,
                    &format!(
                        "SELECT sort_field FROM notes WHERE id = {}",
                        blob(&w.c_note)
                    ),
                )[0][0]
                    .clone()
            };
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let mut first = vec![Body4::salts([U1]).unwrap()];
                first.extend(steps.iter().cloned());
                feed(t, &mut ix, col, 1, &first);
                let a = write(&w.note[0], &f0, "a", stamp(&merged, 2, r#"{"vv":{}}"#, 100));
                let b = write(&w.note[0], &f0, "b", stamp("v", 1, r#"{"vv":{}}"#, 100));
                heritage(t, &mut ix, col, op(0xd1, 1, 1, &[], &a));
                heritage(t, &mut ix, col, op(0xd2, 1, 2, &[], &b));
                ix.settle()?;
                assert_eq!(ix.canonical_writer(&merged)?, merged);
                Ok(())
            })
            .unwrap();
            assert_eq!(sort_field(t.conn()), "b");
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let proof =
                    |wr: &str| write(&w.note[1], "proof", "p", stamp(wr, 1, r#"{"vv":{}}"#, 50));
                heritage(t, &mut ix, col, op(0xc1, 1, 3, &[], &proof("w1")));
                heritage(t, &mut ix, col, op(0xc2, 1, 4, &[], &proof(&merged)));
                ix.settle()?;
                assert_eq!(ix.canonical_writer(&merged)?, "w1");
                Ok(())
            })
            .unwrap();
            assert_eq!(sort_field(t.conn()), "a");
            assert_rebuild_is_identity(t, col);
        });
    }

    /// 名字表不变、只有归回写入者的证据范围变了（BUG-5056 的 `aliasWriterUpto`）：一样整层重建。被测笔记的字段寄存器
    /// 里 `(w1, 2)`（HLC 100）与 `(v, 1)`（上下文 `merged:2`、HLC 90）：范围只到 seq 1 时 `merged:2` 证不到盖住
    /// `(w1, 2)`，两条并发、HLC 大的 `a` 胜；另一条笔记上来了 `(merged, 2)` 与 `(w1, 2)` 的同一条记录，范围升到 2，
    /// `b` 支配 `a`。这条笔记不在这一批碰到的实体里，只有整层重建才会更新它的 `sort_field`。
    #[test]
    fn a_writer_bound_moving_rebuilds_rows_the_batch_did_not_touch() {
        use crate::gen4_ids::rules;
        use crate::store::gen4::derive::tests::{heritage, stamp};
        with(|t, col| {
            put_cfg(t, col);
            let w = twin();
            let merged = format!("merged-{}~w1", rules::merged_writer_hash(U1, "w1").text());
            let f0 = format!("f/{}", rules::field(&w.nt[0], 0).text());
            let write = |entity: &crate::sync2::id::Id, key: &str, value: &str, s| {
                Body4::Edit(Edit4 {
                    kind: EntKind::Note,
                    entity: Key::Uuid(*entity),
                    key: key.to_owned(),
                    value: format!("\"{value}\""),
                    stamp: Some(s),
                    ..native_edit()
                })
            };
            let steps: Vec<Body4> = twin_steps(&w)
                .into_iter()
                .filter(|b| !matches!(b, Body4::Edit(e) if e.key.starts_with("f/")))
                .collect();
            let sort_field = |conn: &Connection| -> String {
                rows(
                    conn,
                    &format!(
                        "SELECT sort_field FROM notes WHERE id = {}",
                        blob(&w.c_note)
                    ),
                )[0][0]
                    .clone()
            };
            let proof = |wr: &str, seq: i64, physical: i64| {
                write(
                    &w.note[1],
                    "proof",
                    "p",
                    stamp(wr, seq, r#"{"vv":{}}"#, physical),
                )
            };
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                let mut first = vec![Body4::salts([U1]).unwrap()];
                first.extend(steps.iter().cloned());
                feed(t, &mut ix, col, 1, &first);
                heritage(t, &mut ix, col, op(0xc1, 1, 1, &[], &proof("w1", 1, 50)));
                heritage(t, &mut ix, col, op(0xc2, 1, 2, &[], &proof(&merged, 1, 50)));
                let ctx = format!(r#"{{"vv":{{"{merged}":2}}}}"#);
                let a = write(&w.note[0], &f0, "a", stamp("w1", 2, r#"{"vv":{}}"#, 100));
                let b = write(&w.note[0], &f0, "b", stamp("v", 1, &ctx, 90));
                heritage(t, &mut ix, col, op(0xd1, 1, 3, &[], &a));
                heritage(t, &mut ix, col, op(0xd2, 1, 4, &[], &b));
                ix.settle()?;
                assert_eq!(ix.canonical_writer(&merged)?, "w1");
                assert_eq!(ix.writer_aliases()?.bound(&merged).map(|b| b.upto), Some(1));
                Ok(())
            })
            .unwrap();
            assert_eq!(sort_field(t.conn()), "a");
            t.tx(|t| {
                let mut ix = Index::new(t, col);
                heritage(
                    t,
                    &mut ix,
                    col,
                    op(0xc3, 1, 5, &[], &proof(&merged, 2, 100)),
                );
                ix.settle()?;
                assert_eq!(ix.writer_aliases()?.bound(&merged).map(|b| b.upto), Some(2));
                Ok(())
            })
            .unwrap();
            assert_eq!(sort_field(t.conn()), "b");
            assert_rebuild_is_identity(t, col);
        });
    }

    proptest! {
        #![proptest_config(ProptestConfig::with_cases(48))]

        /// 任意到达顺序（两台设备各自按序、彼此任意交错）、任意收尾时机：逐条维护出来的缓存层与整份重建相同。
        #[test]
        fn any_arrival_order_maintains_the_same_caches(
            picks in proptest::collection::vec(any::<bool>(), 15),
            settles in proptest::collection::vec(any::<bool>(), 15),
        ) {
            with(|t, col| {
                put_cfg(t, col);
                let (a, b) = script();
                t.tx(|t| {
                    let mut ix = Index::new(t, col);
                    let (mut i, mut j) = (0, 0);
                    for k in 0..a.len() + b.len() {
                        if (picks[k] && i < a.len()) || j == b.len() {
                            land(t, &mut ix, col, 0xa1, &a[i]);
                            i += 1;
                        } else {
                            land(t, &mut ix, col, 0xb2, &b[j]);
                            j += 1;
                        }
                        if settles[k] {
                            ix.settle()?;
                        }
                    }
                    ix.settle()?;
                    Ok(())
                })
                .unwrap();
                assert_eq!(rows(t.conn(), "SELECT COUNT(*) FROM stats")[0][0], "2");
                assert_rebuild_is_identity(t, col);
            });
        }
    }

    /// [super::CACHE_RULES] 与派生排序键的实际口径对表（交接 §44「第六波 导入红测试收尾」）。每一行是一条派生输入、
    /// 当前口径下的输出、以及让这一行输出成为现在这样的那一版修订号（文档注释里的修订表）。
    ///
    /// 钉两件事：
    /// - 派生口径改了（任一行输出变了）就红——改的人要在这里改期望、把那一行的修订号记成新的一版，并升 `CACHE_RULES`；
    /// - 表里最新一版必须等于 `CACHE_RULES`：常量退回去（比如退回 2，`op_wall` 上界还在）就红。
    ///   `a_cache_built_under_older_rules_is_rebuilt_once_on_open` 只钉「旧口径的库开库重建一次」，钉不住这一条。
    #[test]
    fn cache_rules_matches_the_pinned_derivation_table() {
        use crate::anki_import_rules::derived_log_hlc;

        const FOREIGN: &str = r#"{"foreignLog":true}"#;
        // (说明, origin, kind, anki_id, at, extra, op_wall, 期望, 修订号)
        type Row = (
            &'static str,
            &'static str,
            &'static str,
            Option<i64>,
            i64,
            &'static str,
            i64,
            Option<&'static str>,
            i64,
        );
        let table: [Row; 8] = [
            (
                "原生日志：用操作 HLC",
                "dev-a",
                "review",
                None,
                1_000,
                "{}",
                2_000,
                None,
                0,
            ),
            (
                "Anki revlog：(ankiId, 0, anki)，不看操作时刻",
                "anki",
                "review",
                Some(1_699_999_999_000),
                1_699_999_999_000,
                "{}",
                1,
                Some("1699999999000:0:anki"),
                1,
            ),
            (
                "Anki 导入锚点：(at, 1, anki)",
                "anki",
                "importAnchor",
                None,
                1_700_000_000_000,
                "{}",
                1,
                Some("1700000000000:1:anki"),
                1,
            ),
            (
                "外来日志早于操作：(at, 0, fushi)",
                "dev-b",
                "review",
                None,
                1_000,
                FOREIGN,
                2_000,
                Some("1000:0:fushi"),
                2,
            ),
            (
                "外来日志与操作同一毫秒：仍派生",
                "dev-b",
                "review",
                None,
                2_000,
                FOREIGN,
                2_000,
                Some("2000:0:fushi"),
                2,
            ),
            (
                "外来标记不是 true：用操作 HLC",
                "dev-b",
                "review",
                None,
                1_000,
                r#"{"foreignLog":"true"}"#,
                2_000,
                None,
                2,
            ),
            (
                "外来日志晚于操作（伪造的未来时刻）：不派生",
                "dev-b",
                "review",
                None,
                3_000,
                FOREIGN,
                2_000,
                None,
                3,
            ),
            (
                "外来日志远在未来：不派生",
                "dev-b",
                "review",
                None,
                i64::MAX,
                FOREIGN,
                2_000,
                None,
                3,
            ),
        ];
        for (what, origin, kind, anki_id, at, extra, op_wall, want, _) in table {
            assert_eq!(
                derived_log_hlc(origin, kind, anki_id, at, extra, op_wall).as_deref(),
                want,
                "{what}：派生口径变了，改期望、记新修订号并升 CACHE_RULES"
            );
        }
        // 不在日志排序键上的修订（各自由对应模块的测试钉口径）：(说明, 修订号)。
        const ELSEWHERE: [(&str, i64); 11] = [
            (
                "类型不符的值按没写过（registers.rs 的 *_values_of_the_wrong_type_read_as_never_written、本文件 mistyped_values_*）",
                14,
            ),
            (
                "显式出处语言索引（source_languages_follow_note_edits_and_rebuild）",
                13,
            ),
            (
                "改名写入者的旧上下文只换到归回上界（class.rs 的 bounded_writer_rename_* 测试）",
                4,
            ),
            (
                "卡片标志同一层前身取最新写入（registers.rs 的 card_lineage_vectors_* 测试、sync_tests 的 a_cache_with_card_flags_inherited_by_the_old_layer_rule_is_rebuilt_on_open）",
                5,
            ),
            (
                "带盐日志按原始 ID 选副本（anki_copies_with_different_schedules_migrate_cleanly）",
                6,
            ),
            (
                "rwkv_last 与卡行一起物化（derive.rs 的 assert_rwkv_last_matches_replay 守）",
                7,
            ),
            (
                "已删笔记的待裁决只看与删除并发的修改（本文件 deleted_note_with_field_conflict_* 测试）",
                8,
            ),
            (
                "笔记行 term_key 取生效的单词字段（registers.rs 的 word_field_* 测试、本文件 detected_word_field_* 测试）",
                9,
            ),
            (
                "笔记类型的缓存签名（本文件 note_type_edits_that_leave_every_row_alone_* / type_signatures_are_written_in_place_* 测试）",
                10,
            ),
            (
                "查词事件物化进 lookup_ix（cmd/lookups_tests.rs 的 an_old_reader_library_fills_lookups_in_place_on_open）",
                11,
            ),
            (
                "统计归属在环 / 截短血统上的选法（caches.rs 的 hidden_history_cycle_* / truncated_lineage_* 测试、本文件 history_cycle_stats_* 测试）",
                12,
            ),
        ];
        let latest = table
            .iter()
            .map(|r| r.8)
            .chain(ELSEWHERE.iter().map(|r| r.1))
            .max()
            .unwrap();
        assert_eq!(
            super::CACHE_RULES,
            latest,
            "CACHE_RULES 与派生口径对表的最新修订号不一致"
        );
    }

    /// [super::IN_PLACE_UPGRADES] 的形状（BUG-5547 / BUG-5881）：修订号严格递增、都在 `2..=CACHE_RULES` 里；
    /// [super::in_place_path] 只在每一版都登记了时给出步骤（有一版没登记 = 整层重建）。
    #[test]
    fn in_place_upgrades_cover_only_registered_revisions() {
        use super::{CACHE_RULES, IN_PLACE_UPGRADES, InPlaceStep, in_place_path};
        for w in IN_PLACE_UPGRADES.windows(2) {
            assert!(w[0].0 < w[1].0, "修订号要严格递增：{IN_PLACE_UPGRADES:?}");
        }
        for (rev, _) in IN_PLACE_UPGRADES {
            assert!(
                (2..=CACHE_RULES).contains(rev),
                "{rev} 不在 2..={CACHE_RULES}"
            );
        }
        assert_eq!(in_place_path(CACHE_RULES), None, "已是当前");
        assert_eq!(in_place_path(CACHE_RULES + 1), None, "比当前新");
        use InPlaceStep::{
            DeletedPending, LookupFill, MistypedValues, NoteLanguages, RwkvLastFill, StatOwners,
            TypeSignatures, WordField,
        };
        assert_eq!(
            in_place_path(11),
            Some(vec![StatOwners, NoteLanguages, MistypedValues]),
            "11 → 14 只重算含环 / 可能截短的血统分量"
        );
        assert_eq!(
            in_place_path(10),
            Some(vec![LookupFill, StatOwners, NoteLanguages, MistypedValues]),
            "10 → 14 补查词投影并刷新签名、重算统计归属"
        );
        assert_eq!(
            in_place_path(9),
            Some(vec![
                TypeSignatures,
                LookupFill,
                StatOwners,
                NoteLanguages,
                MistypedValues
            ]),
            "9 → 14 写签名、补查词投影、重算统计归属"
        );
        assert_eq!(
            in_place_path(8),
            Some(vec![
                WordField,
                TypeSignatures,
                LookupFill,
                StatOwners,
                NoteLanguages,
                MistypedValues
            ]),
            "8 → 14 重算笔记行的词条键、写签名、补查词投影、重算统计归属"
        );
        assert_eq!(
            in_place_path(7),
            Some(vec![
                DeletedPending,
                WordField,
                TypeSignatures,
                LookupFill,
                StatOwners,
                NoteLanguages,
                MistypedValues
            ]),
            "7 → 14 七步都就地"
        );
        assert_eq!(
            in_place_path(6),
            Some(vec![
                RwkvLastFill,
                DeletedPending,
                WordField,
                TypeSignatures,
                LookupFill,
                StatOwners,
                NoteLanguages,
                MistypedValues
            ]),
            "6 → 14 七步都就地"
        );
        assert_eq!(in_place_path(5), None, "6 不是就地升级来的：整层重建");
        assert_eq!(in_place_path(0), None);
    }

    // ------------------------------------------------------------ 缓存配置记忆（CfgMemo）

    /// 库句柄的缓存配置记忆：什么都没变时第二次直接用记着的那份（同一个 `Arc`）；原文换了（`cache_config_set` 的写法）
    /// 就是新的那份；写事务回滚（原文回到旧值）之后又对回旧值，不会留着回滚掉的那份。
    #[test]
    fn the_cache_config_memo_hits_until_the_config_text_changes() {
        use std::sync::Arc;
        with(|t, col| {
            put_cfg(t, col);
            let memo = Arc::new(super::CfgMemo::default());
            let tm = Truth::with_cfg_memo(t.conn(), memo.clone());
            let get = || Index::new(&tm, col).cache_config().unwrap().unwrap();
            let a = get();
            assert_eq!(memo.len(), 1);
            assert!(Arc::ptr_eq(&a, &get()), "nothing changed: the memo answers");
            assert_eq!(a.default_deck(), id(DECK).text());

            let other = id(0xd7).text();
            let cfg = json!({"defaultDeck": other}).to_string();
            tm.tx(|t| t.set_derive_cfg(col, CFG_KEY, Some(&cfg)))
                .unwrap();
            let b = get();
            assert!(!Arc::ptr_eq(&a, &b));
            assert_eq!(b.default_deck(), other);
            assert!(Arc::ptr_eq(&b, &get()));

            // 事务里改了原文、读过（记忆里是这份）、然后回滚：之后读到的是回滚后的原文。
            let third = id(0xd8).text();
            let cfg3 = json!({"defaultDeck": third}).to_string();
            let _ = tm.tx(|t| -> Result<(), String> {
                t.set_derive_cfg(col, CFG_KEY, Some(&cfg3))?;
                assert_eq!(
                    Index::new(t, col).cache_config()?.unwrap().default_deck(),
                    third
                );
                Err("roll back".into())
            });
            assert_eq!(get().default_deck(), other);
            // 没有原文：None，也不留记忆以外的东西。
            tm.tx(|t| t.set_derive_cfg(col, CFG_KEY, None)).unwrap();
            assert!(Index::new(&tm, col).cache_config().unwrap().is_none());
        });
    }

    /// 原文没变、但原文里 ID 的规范形变了（盐随远程操作到达：带盐的内置默认牌组此后归到规范的那个）：记忆核对不上，
    /// 现算出新的规范形，与不带记忆现算的逐字相同。失效不靠写路径通知，收段 / 远程写入 / 回滚都落在这一条核对上。
    #[test]
    fn the_cache_config_memo_follows_canonical_ids_when_salts_arrive() {
        use crate::gen4_ids::rules::{self, CANONICAL};
        use std::sync::Arc;
        with(|t, col| {
            let salted = rules::builtin_default_deck(Some(U1)).text();
            let canon = rules::builtin_default_deck(CANONICAL).text();
            assert_ne!(salted, canon);
            let cfg = json!({"defaultDeck": salted}).to_string();
            t.tx(|t| t.set_derive_cfg(col, CFG_KEY, Some(&cfg)))
                .unwrap();
            let memo = Arc::new(super::CfgMemo::default());
            let tm = Truth::with_cfg_memo(t.conn(), memo.clone());
            let get = || Index::new(&tm, col).cache_config().unwrap().unwrap();
            let before = get();
            assert_eq!(before.default_deck(), salted, "the salt is not known yet");
            assert!(Arc::ptr_eq(&before, &get()));
            tm.tx(|t| {
                let mut ix = Index::new(t, col);
                feed(t, &mut ix, col, 1, &[Body4::salts([U1]).unwrap()]);
                ix.settle()?;
                Ok(())
            })
            .unwrap();
            let after = get();
            assert_eq!(after.default_deck(), canon);
            assert_eq!(
                Index::new(t, col)
                    .cache_config()
                    .unwrap()
                    .unwrap()
                    .default_deck(),
                after.default_deck(),
                "memo and a fresh parse agree"
            );
        });
    }

    /// 原文里有 `\u` 转义：转义拼出的 ID 不在原文字面里，核对会漏，不记（每次现算）。
    #[test]
    fn a_config_with_unicode_escapes_is_not_memoized() {
        use std::sync::Arc;
        with(|t, col| {
            // 反斜杠 + `u0041`（JSON 里的 "A"）。
            let backslash = char::from(92u8);
            let cfg = format!(
                r#"{{"defaultDeck": "{}", "note": "{backslash}u0041"}}"#,
                id(DECK).text()
            );
            t.tx(|t| t.set_derive_cfg(col, CFG_KEY, Some(&cfg)))
                .unwrap();
            let memo = Arc::new(super::CfgMemo::default());
            let tm = Truth::with_cfg_memo(t.conn(), memo.clone());
            let cfg = Index::new(&tm, col).cache_config().unwrap().unwrap();
            assert_eq!(cfg.default_deck(), id(DECK).text());
            assert_eq!(memo.len(), 0);
        });
    }
}
