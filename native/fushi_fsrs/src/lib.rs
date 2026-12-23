//! Fushi SRS 排程内核：fsrs-rs 的薄 C ABI。
//!
//! 设计（docs/specs/2026-10-14-fushi-srs-design.md「PR1」）：
//! - 五个平台 + 无头服务端都调这一份 Rust，不维护第二套公式。
//! - 每个接口带 algorithm（"fsrs6" / "fsrs7"），两种算法编进同一个库。
//! - 请求 / 响应走 UTF-8 JSON：签名少、Dart 侧不用为每个结构体写 FFI 布局，
//!   fsrs-rs 升级带来的 API 变化只影响这一层（Dart 不感知 rev）。
//! - elapsed 一律是**小数天**（f32）：FSRS-7 的优势来自当天内复习（含当天复习那张表），
//!   传整数天会把它抹掉（第六轮审查第 12 条）。FSRS-6 在 fsrs-rs 内部按 Anki 口径取整。
//! - 响应恒为 `{"ok": <结果>}` 或 `{"error": "<原因>"}`；任何 panic 都被接住转成 error，不越过 FFI 边界。
//!
//! 导出符号（与 packages/fushi_srs/lib/src/ffi/fushi_fsrs_bindings.dart 的 lookup 名一一对应）：
//!   ffsrs_call / ffsrs_fit / ffsrs_retrievability_batch / ffsrs_free_string /
//!   ffsrs_zstd_decompress / ffsrs_zstd_decompress_file / ffsrs_free_bytes / ffsrs_abi_version /
//!   ffsrs_search_dupe_norm_batch
//!   （AnkiConnect 查重规范形，见 search.rs；搜索求值走浏览会话 store/browse.rs，经 v2 分发器）/
//!   ffsrs_history_states / ffsrs_history_select / ffsrs_import_equivalent
//!   （卡片历史内核：有效日志选取与当前排程状态、Anki 导入判重，见 history.rs）/
//!   ffsrs_materialize
//!   （字段寄存器内核：修改记录 → 寄存器 → 物化视图，见 registers.rs；排序键 ordering.rs、
//!   释义样式去重规范形 style_dedup.rs 两边共用） /
//!   ffsrs_memory_input / ffsrs_rwkv_now_rows
//!   （投影：记忆状态输入、RWKV 此刻行，见 projection.rs；srs.db 直读命令在 store/ffi.rs）/
//!   ffsrs_boot_time_ms
//!   （开机时钟：含睡眠、不受改系统时间影响，可信时间按它推算，见 boot_clock.rs）/
//!   ffsrs_predict_tss / ffsrs_calibration_report
//!   （复习统计页的校准图与 UM+：FSRS 时间序列切分的留出预测、分箱与自助法区间，见 calibration.rs）/
//!   ffsrs_volume_free_bytes / ffsrs_volume_id
//!   （某路径所在卷的可用空间与卷身份：app 与无头服务端写备份前查空间，与复习库压缩共用 store/compact.rs 的平台实现）
//!   ffsrs_age_encrypt
//!   （捐赠内容的设备端 age 加密，见 donation_seal.rs）

// 让 cargo 的新鲜度指纹带上「这是哪个 worktree」：多个 worktree 共用一个 CARGO_TARGET_DIR 时，没有它会把别的
// worktree 编出的产物当成本 worktree 的直接用（假绿 / 假红）。值来自仓库根 .cargo/config.toml 的 [env]，不进产物。
// 每个 native crate 的入口文件都要有这一行（守卫 fushi/test/build/native_crate_worktree_fingerprint_guard_test.dart）。
const _: Option<&str> = option_env!("FUSHI_WORKTREE_ROOT");

pub mod anki_import_rules;
pub mod boot_clock;
pub mod calibration;
pub mod card_cache;
pub mod donation_seal;
pub mod gen4;
pub mod history;
pub mod ordering;
pub mod projection;
pub mod registers;
pub mod search;
pub mod store;
pub mod style_dedup;
pub mod sync2;
pub mod text_import;

/// 协议 4 的规范 ID 与别名规则；Dart 经 `ffsrs_call` 的 `ids` 向它要 ID（见模块说明）。
pub mod gen4_ids;

use std::ffi::{CStr, CString, c_char};
use std::io::Read;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;

use fsrs::{
    CombinedProgressState, ComputeParametersInput, ComputeParametersVersion, DEFAULT_PARAMETERS,
    FSRS, FSRS6_DEFAULT_PARAMETERS, FSRSError, FSRSItem, FSRSReview, MemoryState,
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

/// C ABI 版本。Dart 侧加载时比对，不一致视为库不可用（不崩）。4：删掉整批搜索语料的 `ffsrs_search_corpus_*` / `ffsrs_search_chunk_*`（L-5）。
/// 5：`ffsrs_history_select` 列模式每条日志从 3 个串改为 4 个串（多 cardId，`offs` 长 `4n+1`；BUG-4218）。
/// 6：复习统计页的校准图 / UM+（`ffsrs_predict_tss` / `ffsrs_calibration_report` / `ffsrs_store_calibration_items`）。
/// 7：删掉 srs.db 只读会话 `ffsrs_store_read_begin` / `_read_query` / `_read_end`（G5：Dart 读 srs.db 只发内核读命令），
/// `ffsrs_store_diag_counts` 去掉「没结束的只读会话」一项（8 → 7 项）。
/// 8：SRS 换代（S1）：删掉 `ffsrs_store_open`（按 `srs.db` 路径打开协议 3 的库），换成 `ffsrs_store_open_mode`（按 profile
/// 目录打开新代库 `srs4.db`，Primary / Secondary，新返回码 `STORE_NOT_MIGRATED` / `STORE_MIGRATING` /
/// `STORE_LEGACY_UNMIGRATED`）；`ffsrs_store_sync2` 的命令经新代分发器；迁移的全局命令 `gen4_migrate_*` 走 [dispatch]。
/// 同列车（G7-6）另删协议 1 主库搬迁的 `ffsrs_store_legacy_abort` / `_begin` / `_commit` / `_mark_none` / `_page` /
/// `_state`（换代后只报 Unwired）；ABI 8 尚未发布（develop 仍是 7），所以不另升 9，verify_abi.sh 下界同步改 35。
/// 9：加 `ffsrs_volume_free_bytes` / `ffsrs_volume_id`（自动备份第五期：写备份 / 还原点前查卷的可用空间，同一个卷上的
/// 几个目标按卷身份合计）。只加不删，但旧库缺这个
/// 符号、绑定在加载时就查不到，所以照规矩升版本。
/// 10：查词捐赠分支单独增加 ffsrs_age_encrypt，未含卷 API。
/// 11：合流后同时提供卷 API 和捐赠加密，拒绝两种不完整的旧符号集。
/// 12：`study` 回包 `counts` 每行加第 10 项「每日上限截断前的合格复习数」，旧库的回包没有它。
/// 13：`dup_groups` 自己去掉标过「不是重复」的对（以前由 Dart 去；旧库配新绑定会让用户标过的建议不声不响地回来），`study`
/// 支持 `then`，读命令加 `attention`、`reviewed_decks` 换成 `limit_unit_legacy`。
/// 14：读命令加 `note_fields`（成批只读几个字段的原文），旧库没有它、「按词频重排新卡」会报未知读命令。
/// 15：`import_drafts` 的输入可以是多个字节块、按序接起来是整份，请求认 `echoEdits`。旧库只读第一块：一批里后面的草稿会
/// 不声不响地丢掉。
pub const ABI_VERSION: i32 = 15;

/// 钉定的 fsrs-rs 源码版本，写进参数组的 algorithmRev：crates.io `fsrs = "=7.0.0"` 包内 `.cargo_vcs_info.json`
/// 记的发布提交（与 GitHub tag v7.0.0 的 `47b8a16f…` 是同父的两个 bump 提交，只差 Cargo.toml / Cargo.lock）。
/// 升级 fsrs 时改成新包 `.cargo_vcs_info.json` 的提交，并把旧值移进 [`SUPERSEDED_FSRS_RS_REVS`]。
pub const FSRS_RS_REV: &str = "c114a02fcd3108024e62c2bf8529be4329d7cbb6";

/// 本库取代了的旧 fsrs-rs 源码版本（只增不删）。这些 rev 产出的参数组本机认识：照常参与自动优化，
/// 不当成「更新版本产出、本机不认识」的参数组（设计稿铁律 F）。
/// - `0a5737406a0c…`：FSRS-7 发版前钉的 fsrs-rs 主干 git rev（2026-10-14 至 7.0.0）。
pub const SUPERSEDED_FSRS_RS_REVS: &[&str] = &["0a5737406a0c5c7a5259b144738cbe4a0b649d76"];

/// 本库认识的全部 fsrs-rs 源码版本：当前版本在前，其后是取代了的旧版本。
fn known_fsrs_rs_revs() -> Vec<&'static str> {
    std::iter::once(FSRS_RS_REV)
        .chain(SUPERSEDED_FSRS_RS_REVS.iter().copied())
        .collect()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Algorithm {
    Fsrs6,
    Fsrs7,
}

impl Algorithm {
    fn parse(value: &str) -> Result<Self, String> {
        match value {
            "fsrs6" => Ok(Self::Fsrs6),
            "fsrs7" => Ok(Self::Fsrs7),
            other => Err(format!("unknown algorithm: {other}")),
        }
    }

    fn param_len(self) -> usize {
        match self {
            Self::Fsrs6 => 21,
            Self::Fsrs7 => 34,
        }
    }

    fn defaults(self) -> Vec<f32> {
        match self {
            Self::Fsrs6 => FSRS6_DEFAULT_PARAMETERS.to_vec(),
            Self::Fsrs7 => DEFAULT_PARAMETERS.to_vec(),
        }
    }

    fn compute_version(self) -> ComputeParametersVersion {
        match self {
            Self::Fsrs6 => ComputeParametersVersion::Fsrs6,
            Self::Fsrs7 => ComputeParametersVersion::Fsrs7,
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq)]
pub struct Memory {
    /// stability（天）
    pub s: f32,
    /// difficulty（1..10）
    pub d: f32,
    /// FSRS-7 的快速稳定性分量；FSRS-6 恒等于 s。
    #[serde(default)]
    pub sf: Option<f32>,
}

impl Memory {
    fn to_fsrs(self) -> MemoryState {
        MemoryState {
            stability: self.s,
            difficulty: self.d,
            stability_fast: self.sf.unwrap_or(self.s),
        }
    }
}

/// 优化 / 评估的训练集，打包形态（`ffsrs_fit` 的输入，BUG-3745）。
///
/// 每张卡只传一份完整历史（`ratings` / `delta_days` 按 `card_offsets` 切段），外加按评分时刻排好序的
/// 训练条目 `(item_cards[i], item_lengths[i])`：第 i 条 = 卡 `item_cards[i]` 的前 `item_lengths[i]` 次评分。
/// fsrs-rs 的 API 收 `Vec<FSRSItem>`（每条自带一份前缀），前缀在这里展开：Dart 侧与 FFI 边界只有
/// O(总评分数) 的数据，展开后的 O(Σ 前缀长度) 只存在于本次调用期间的 Rust 堆上。
struct TrainingSet<'a> {
    ratings: &'a [u8],
    delta_days: &'a [f32],
    card_offsets: &'a [u32],
    /// 每张卡的 ID（可空）；按条目展开成 fsrs-rs 要的「与 train_set 对齐的 card_ids」。
    card_ids: Option<&'a [i64]>,
    item_cards: &'a [u32],
    item_lengths: &'a [u32],
}

impl TrainingSet<'_> {
    fn validate(&self) -> Result<(), String> {
        let n_cards = self.card_offsets.len().saturating_sub(1);
        if self.card_offsets.first() != Some(&0) {
            return Err("bad training set: card_offsets must start at 0".into());
        }
        if self.card_offsets.windows(2).any(|w| w[0] > w[1]) {
            return Err("bad training set: card_offsets must be non-decreasing".into());
        }
        if self.card_offsets[n_cards] as usize != self.ratings.len() {
            return Err("bad training set: card_offsets do not cover the reviews".into());
        }
        if self.card_ids.is_some_and(|ids| ids.len() != n_cards) {
            return Err("bad training set: one card id per card".into());
        }
        for (&card, &len) in self.item_cards.iter().zip(self.item_lengths) {
            let card = card as usize;
            if card >= n_cards {
                return Err(format!("bad training set: item card {card} out of range"));
            }
            let history = (self.card_offsets[card + 1] - self.card_offsets[card]) as usize;
            if len == 0 || len as usize > history {
                return Err(format!(
                    "bad training set: prefix length {len} for a {history}-review card"
                ));
            }
        }
        Ok(())
    }

    /// 展开成 fsrs-rs 的条目（顺序 = 输入顺序，即按评分时刻）。`with_card_ids` 时同时给出对齐的 card_ids。
    fn expand(&self, with_card_ids: bool) -> (Vec<FSRSItem>, Option<Vec<i64>>) {
        let items = self
            .item_cards
            .iter()
            .zip(self.item_lengths)
            .map(|(&card, &len)| {
                let from = self.card_offsets[card as usize] as usize;
                let to = from + len as usize;
                FSRSItem {
                    reviews: self.ratings[from..to]
                        .iter()
                        .zip(&self.delta_days[from..to])
                        .map(|(&rating, &delta_t)| FSRSReview {
                            rating: rating as u32,
                            delta_t,
                        })
                        .collect(),
                }
            })
            .collect();
        let card_ids = match (with_card_ids, self.card_ids) {
            (true, Some(ids)) => Some(self.item_cards.iter().map(|&c| ids[c as usize]).collect()),
            _ => None,
        };
        (items, card_ids)
    }
}

/// 参数校验：个数必须与算法一致，取值有限；空 = 该算法默认参数。
/// Dart 侧「参数加载校验」（#4278）与 PR3b 导入校验都走这里。
fn build_model(algorithm: Algorithm, params: Option<&Value>) -> Result<FSRS, String> {
    let params: Vec<f32> = match params {
        None | Some(Value::Null) => algorithm.defaults(),
        Some(value) => {
            serde_json::from_value(value.clone()).map_err(|e| format!("bad params: {e}"))?
        }
    };
    let params = if params.is_empty() {
        algorithm.defaults()
    } else {
        params
    };
    if params.len() != algorithm.param_len() {
        return Err(format!(
            "invalid parameter count {} for {:?} (expected {})",
            params.len(),
            algorithm,
            algorithm.param_len()
        ));
    }
    if params.iter().any(|v| !v.is_finite()) {
        return Err("parameters must be finite".into());
    }
    FSRS::new(&params).map_err(|e| format!("invalid parameters: {e:?}"))
}

fn str_field<'a>(req: &'a Value, key: &str) -> Result<&'a str, String> {
    req.get(key)
        .and_then(Value::as_str)
        .ok_or_else(|| format!("missing string field `{key}`"))
}

fn f32_field(req: &Value, key: &str) -> Result<f32, String> {
    req.get(key)
        .and_then(Value::as_f64)
        .map(|v| v as f32)
        .ok_or_else(|| format!("missing number field `{key}`"))
}

fn memory_field(req: &Value, key: &str) -> Result<Option<Memory>, String> {
    match req.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(v) => serde_json::from_value(v.clone())
            .map(Some)
            .map_err(|e| format!("bad `{key}`: {e}")),
    }
}

fn dispatch(req: &Value) -> Result<Value, String> {
    let op = str_field(req, "op")?;
    match op {
        "version" => Ok(json!({
            "abi": ABI_VERSION,
            "fsrsRev": FSRS_RS_REV,
            "knownFsrsRevs": known_fsrs_rs_revs(),
        })),
        // 根上的 ID 与同步目录名（gen4_ids/derive.rs）。
        "ids" => gen4_ids::derive::derive(req),
        // SRS 换代的迁移（store/gen4/kernel.rs `global`）：不针对已打开的库（没迁移的目录根本打不开新代库）。
        "gen4_migrate_status"
        | "gen4_migrate_profiles"
        | "gen4_migrate_run"
        | "gen4_migrate_cancel"
        | "gen4_retained_state"
        | "gen4_retained_delete"
        | "gen4_proto1_import" => store::gen4::kernel::global(op, req),
        // 复习卡文本导入（CSV / TSV / TXT）的解析：一次读完整个文件（text_import.rs）。
        "text_import_parse" => text_import::dispatch(req),
        "defaults" => {
            let algorithm = Algorithm::parse(str_field(req, "algorithm")?)?;
            Ok(json!({ "params": algorithm.defaults(), "count": algorithm.param_len() }))
        }
        "validate" => {
            let algorithm = Algorithm::parse(str_field(req, "algorithm")?)?;
            build_model(algorithm, req.get("params"))?;
            Ok(json!(true))
        }
        "retrievability" => {
            let algorithm = Algorithm::parse(str_field(req, "algorithm")?)?;
            let model = build_model(algorithm, req.get("params"))?;
            let memory =
                memory_field(req, "memory")?.ok_or_else(|| "missing `memory`".to_string())?;
            let elapsed = f32_field(req, "elapsedDays")?;
            Ok(json!(
                model.current_retrievability(memory.to_fsrs(), elapsed)
            ))
        }
        other => Err(format!("unknown op: {other}")),
    }
}

fn respond(result: Result<Value, String>) -> *mut c_char {
    let body = match result {
        Ok(v) => json!({ "ok": v }),
        Err(e) => json!({ "error": e }),
    };
    CString::new(body.to_string())
        .unwrap_or_else(|_| CString::new("{\"error\":\"nul in response\"}").unwrap())
        .into_raw()
}

fn read_request(request: *const c_char) -> Result<Value, String> {
    if request.is_null() {
        return Err("null request".into());
    }
    let text = unsafe { CStr::from_ptr(request) }
        .to_str()
        .map_err(|e| format!("request is not utf-8: {e}"))?;
    serde_json::from_str(text).map_err(|e| format!("request is not json: {e}"))
}

/// 通用入口：请求 JSON → 响应 JSON。返回值必须用 [ffsrs_free_string] 释放。
#[no_mangle]
pub extern "C" fn ffsrs_call(request: *const c_char) -> *mut c_char {
    let outcome = catch_unwind(AssertUnwindSafe(|| {
        read_request(request).and_then(|r| dispatch(&r))
    }));
    respond(outcome.unwrap_or_else(|_| Err("panic in fushi_fsrs".into())))
}

/// 参数优化与评估（同步、阻塞，调用方放后台 isolate）。
///
/// `request`：`{"op","algorithm","params"?}`，op 取
/// - `compute_parameters`：参数优化，响应 `{"ok":{"params":[...],"count":N}}`；
///   `card_ids` 非空时按条目对齐传给 fsrs-rs（FSRS-7 同卡前缀按扩展窗口训练）；
/// - `evaluate`：给定参数的训练集内评估（只用于展示），响应 `{"ok":{"logLoss","rmseBins"}}`；
/// - `evaluate_tss`：时间序列切分的外样本评估（第六轮审查第 11 条）：每折只用之前的数据训练、在之后的数据上评估，
///   FSRS-7 34 个参数在训练集内过拟合的优势不会被算进去。条目必须按复习时间排好序。
///
/// 两种评估与旧的 JSON 口径一致，不带 card_ids。训练集见 [TrainingSet]：
/// `ratings` / `delta_days` 长 `n_reviews`，`card_offsets` 长 `n_cards + 1`，`card_ids` 长 `n_cards`（可空），
/// `item_cards` / `item_lengths` 长 `n_items`。
///
/// - `cancel`：调用方持有的 int32，任意线程写非 0 即请求取消；取消后返回 `{"error":"cancelled"}`，不留半成品。
/// - `progress`：长度 2 的 int64 数组 [已处理, 总数]，参数优化运行中持续写入，可从别的 isolate 读。
///   两者都可为空指针，只对 `compute_parameters` 生效。
/// `ffsrs_fit` / `ffsrs_predict_tss` 共用的训练集入口：校验缓冲指针、按长度切片并整体校验。
/// 调用方自己的输出缓冲（`out`）由调用方先行检查。
#[allow(clippy::too_many_arguments)]
fn training_set_from_raw<'a>(
    ratings: *const u8,
    delta_days: *const f32,
    n_reviews: usize,
    card_offsets: *const u32,
    card_ids: *const i64,
    n_cards: usize,
    item_cards: *const u32,
    item_lengths: *const u32,
    n_items: usize,
) -> Result<TrainingSet<'a>, String> {
    if card_offsets.is_null()
        || item_cards.is_null()
        || item_lengths.is_null()
        || (n_reviews > 0 && (ratings.is_null() || delta_days.is_null()))
    {
        return Err("null buffer".into());
    }
    let set = TrainingSet {
        ratings: bytes(ratings, n_reviews),
        delta_days: bytes(delta_days, n_reviews),
        card_offsets: bytes(card_offsets, n_cards + 1),
        card_ids: (!card_ids.is_null()).then(|| bytes(card_ids, n_cards)),
        item_cards: bytes(item_cards, n_items),
        item_lengths: bytes(item_lengths, n_items),
    };
    set.validate()?;
    Ok(set)
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn ffsrs_fit(
    request: *const c_char,
    ratings: *const u8,
    delta_days: *const f32,
    n_reviews: usize,
    card_offsets: *const u32,
    card_ids: *const i64,
    n_cards: usize,
    item_cards: *const u32,
    item_lengths: *const u32,
    n_items: usize,
    cancel: *const AtomicI32,
    progress: *const AtomicI64,
) -> *mut c_char {
    let cancel_addr = cancel as usize;
    let progress_addr = progress as usize;
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Value, String> {
        let req = read_request(request)?;
        let op = str_field(&req, "op")?;
        let algorithm = Algorithm::parse(str_field(&req, "algorithm")?)?;
        if n_items == 0 {
            return Err("not enough data".into());
        }
        let set = training_set_from_raw(
            ratings,
            delta_days,
            n_reviews,
            card_offsets,
            card_ids,
            n_cards,
            item_cards,
            item_lengths,
            n_items,
        )?;
        match op {
            "compute_parameters" => {
                let (items, card_ids) = set.expand(true);
                let state = CombinedProgressState::new_shared();
                let done = Arc::new(AtomicBool::new(false));
                let watcher =
                    spawn_watcher(state.clone(), done.clone(), cancel_addr, progress_addr);
                let input = ComputeParametersInput {
                    train_set: items,
                    card_ids,
                    progress: Some(state.clone()),
                    model_version: algorithm.compute_version(),
                    ..Default::default()
                };
                let result = fsrs::compute_parameters(input);
                done.store(true, Ordering::SeqCst);
                let _ = watcher.join();
                let cancelled = cancel_addr != 0
                    && unsafe { &*(cancel_addr as *const AtomicI32) }.load(Ordering::SeqCst) != 0;
                if cancelled {
                    return Err("cancelled".into());
                }
                let params = result.map_err(|e| format!("compute_parameters: {e:?}"))?;
                Ok(json!({ "params": params, "count": params.len() }))
            }
            "evaluate" => {
                // 训练集内评估：只用于展示「当前参数在这份数据上的 log loss」。
                // 跨算法 / 新旧参数的采用判定一律用 evaluate_tss（外样本），见 PR6。
                let model = build_model(algorithm, req.get("params"))?;
                let (items, _) = set.expand(false);
                let eval = model
                    .evaluate(items, |_| true)
                    .map_err(|e| format!("evaluate: {e:?}"))?;
                Ok(json!({ "logLoss": eval.log_loss, "rmseBins": eval.rmse_bins }))
            }
            "evaluate_tss" => {
                let (items, _) = set.expand(false);
                let input = ComputeParametersInput {
                    train_set: items,
                    model_version: algorithm.compute_version(),
                    ..Default::default()
                };
                let eval = fsrs::evaluate_with_time_series_splits(input, |_| true)
                    .map_err(|e| format!("evaluate_tss: {e:?}"))?;
                Ok(json!({ "logLoss": eval.log_loss, "rmseBins": eval.rmse_bins }))
            }
            other => Err(format!("unknown fit op: {other}")),
        }
    }));
    respond(outcome.unwrap_or_else(|_| Err("panic in fushi_fsrs".into())))
}

fn spawn_watcher(
    state: Arc<Mutex<CombinedProgressState>>,
    done: Arc<AtomicBool>,
    cancel_addr: usize,
    progress_addr: usize,
) -> thread::JoinHandle<()> {
    thread::spawn(move || {
        loop {
            let finished = done.load(Ordering::SeqCst);
            if let Ok(mut s) = state.lock() {
                if cancel_addr != 0
                    && unsafe { &*(cancel_addr as *const AtomicI32) }.load(Ordering::SeqCst) != 0
                {
                    s.want_abort = true;
                }
                if progress_addr != 0 {
                    let p = progress_addr as *const AtomicI64;
                    unsafe {
                        (*p).store(s.current() as i64, Ordering::SeqCst);
                        (*p.add(1)).store(s.total() as i64, Ordering::SeqCst);
                    }
                }
            }
            if finished {
                break;
            }
            thread::sleep(Duration::from_millis(50));
        }
    })
}

/// 时间序列切分的留出预测（复习统计页的校准图 / UM+）：训练集按评分时刻切成 `folds + 1` 段，第 k 折只用第 k 段
/// 之前的条目训练参数，再预测第 k 段每一条作答前的可提取度——模型从没见过它预测的那些复习（与
/// `evaluate_tss` 同一切分，fsrs-rs `TimeSeriesSplit`；kuma3-anki-core 的 `FsrsCalibrationFinalFit` 同一做法）。
/// 第一段只训练不预测。某一折数据不够训练（fsrs-rs NotEnoughData）就跳过那一折。
///
/// 训练集参数同 [ffsrs_fit]（条目必须按复习时间排好序，要有卡 ID）；`request` = `{"algorithm", "folds"?}`（缺省 5）；
/// `out` 长 `n_items`：第 i 条的预测，没预测的写 NaN。`progress` = `[已完成, 总数]`（按折累加各折的训练进度）。
/// 响应 `{"ok":{"folds":训练成功的折数,"predicted":条数}}` / `{"error":"…"}`，用 [ffsrs_free_string] 释放。
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn ffsrs_predict_tss(
    request: *const c_char,
    ratings: *const u8,
    delta_days: *const f32,
    n_reviews: usize,
    card_offsets: *const u32,
    card_ids: *const i64,
    n_cards: usize,
    item_cards: *const u32,
    item_lengths: *const u32,
    n_items: usize,
    out: *mut f32,
    cancel: *const AtomicI32,
    progress: *const AtomicI64,
) -> *mut c_char {
    let cancel_addr = cancel as usize;
    let progress_addr = progress as usize;
    let out_addr = out as usize;
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Value, String> {
        let req = read_request(request)?;
        let algorithm = Algorithm::parse(str_field(&req, "algorithm")?)?;
        let folds = req.get("folds").and_then(Value::as_u64).unwrap_or(5) as usize;
        if folds == 0 {
            return Err("folds must be positive".into());
        }
        if n_items == 0 {
            return Err("not enough data".into());
        }
        if out_addr == 0 {
            return Err("null buffer".into());
        }
        let set = training_set_from_raw(
            ratings,
            delta_days,
            n_reviews,
            card_offsets,
            card_ids,
            n_cards,
            item_cards,
            item_lengths,
            n_items,
        )?;
        let (items, ids) = set.expand(true);
        let ids = ids.ok_or("card ids required")?;
        let out = unsafe { std::slice::from_raw_parts_mut(out_addr as *mut f32, n_items) };
        out.fill(f32::NAN);
        let segment = n_items / (folds + 1);
        if segment == 0 {
            return Err("not enough data".into());
        }
        let cancelled = || {
            cancel_addr != 0
                && unsafe { &*(cancel_addr as *const AtomicI32) }.load(Ordering::SeqCst) != 0
        };
        let mut trained = 0usize;
        let mut predicted = 0usize;
        for k in 0..folds {
            let start = (k + 1) * segment;
            let end = if k == folds - 1 {
                n_items
            } else {
                (k + 2) * segment
            };
            let state = CombinedProgressState::new_shared();
            let done = Arc::new(AtomicBool::new(false));
            let watcher = spawn_fold_watcher(
                state.clone(),
                done.clone(),
                cancel_addr,
                progress_addr,
                k,
                folds,
            );
            let result = fsrs::compute_parameters(ComputeParametersInput {
                train_set: items[..start].to_vec(),
                card_ids: Some(ids[..start].to_vec()),
                progress: Some(state.clone()),
                model_version: algorithm.compute_version(),
                ..Default::default()
            });
            done.store(true, Ordering::SeqCst);
            let _ = watcher.join();
            if cancelled() {
                return Err("cancelled".into());
            }
            let params = match result {
                Ok(p) => p,
                Err(FSRSError::NotEnoughData) => continue,
                Err(e) => return Err(format!("compute_parameters: {e:?}")),
            };
            let model = FSRS::new(&params).map_err(|e| format!("invalid parameters: {e:?}"))?;
            let fold = model
                .predict_retrievability_with_card_ids(
                    items[start..end].to_vec(),
                    ids[start..end].to_vec(),
                    |_| !cancelled(),
                )
                .map_err(|e| match e {
                    FSRSError::Interrupted => "cancelled".to_string(),
                    e => format!("predict: {e:?}"),
                })?;
            out[start..end].copy_from_slice(&fold);
            trained += 1;
            predicted += fold.len();
        }
        Ok(json!({ "folds": trained, "predicted": predicted }))
    }));
    respond(outcome.unwrap_or_else(|_| Err("panic in fushi_fsrs".into())))
}

/// [ffsrs_predict_tss] 的看门线程：第 `fold` 折的训练进度折进总进度 `[fold·T + 当前, folds·T]`（T = 一折的总量）。
fn spawn_fold_watcher(
    state: Arc<Mutex<CombinedProgressState>>,
    done: Arc<AtomicBool>,
    cancel_addr: usize,
    progress_addr: usize,
    fold: usize,
    folds: usize,
) -> thread::JoinHandle<()> {
    thread::spawn(move || {
        loop {
            let finished = done.load(Ordering::SeqCst);
            if let Ok(mut s) = state.lock() {
                if cancel_addr != 0
                    && unsafe { &*(cancel_addr as *const AtomicI32) }.load(Ordering::SeqCst) != 0
                {
                    s.want_abort = true;
                }
                if progress_addr != 0 {
                    let total = s.total().max(1) as i64;
                    let current = if finished { total } else { s.current() as i64 };
                    let p = progress_addr as *const AtomicI64;
                    unsafe {
                        (*p).store(fold as i64 * total + current, Ordering::SeqCst);
                        (*p.add(1)).store(folds as i64 * total, Ordering::SeqCst);
                    }
                }
            }
            if finished {
                break;
            }
            thread::sleep(Duration::from_millis(50));
        }
    })
}

/// 校准图与 UM+ 的一整份结果（[calibration::report]），一次调用：
///
/// - 样本 `n` 条（与 `ffsrs_store_calibration_items` 的条目一一对应）：`cards` / `tags`（复习日志数字 ID）/ `ats`（毫秒）/
///   `elapsed`（距上次评分的复习日天数）/ `actual`（1 = 记住）/ `fsrs`（[ffsrs_predict_tss] 的预测，NaN = 没有）；
/// - RWKV 回放预测 `n_rwkv` 条：`rwkv_tags` 与 `rwkv_preds`（可为 0 条）；
/// - 范围 `n_scope` 张卡（0 = 全部）。
///
/// `request` = `{"from"?: 毫秒, "to"?: 毫秒, "minElapsedDays"?: 1}`；响应见 [calibration::report]。
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn ffsrs_calibration_report(
    request: *const c_char,
    n: usize,
    cards: *const i64,
    tags: *const i64,
    ats: *const i64,
    elapsed: *const i64,
    actual: *const i64,
    fsrs: *const f32,
    n_rwkv: usize,
    rwkv_tags: *const i64,
    rwkv_preds: *const f32,
    n_scope: usize,
    scope_cards: *const i64,
) -> *mut c_char {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Value, String> {
        let req = read_request(request)?;
        if n > 0
            && (cards.is_null()
                || tags.is_null()
                || ats.is_null()
                || elapsed.is_null()
                || actual.is_null()
                || fsrs.is_null())
        {
            return Err("null buffer".into());
        }
        if (n_rwkv > 0 && (rwkv_tags.is_null() || rwkv_preds.is_null()))
            || (n_scope > 0 && scope_cards.is_null())
        {
            return Err("null buffer".into());
        }
        let samples = calibration::Samples {
            cards: bytes(cards, n),
            tags: bytes(tags, n),
            ats: bytes(ats, n),
            elapsed: bytes(elapsed, n),
            actual: bytes(actual, n),
            fsrs: bytes(fsrs, n),
        };
        let rwkv: std::collections::HashMap<i64, f32> = bytes(rwkv_tags, n_rwkv)
            .iter()
            .copied()
            .zip(bytes(rwkv_preds, n_rwkv).iter().copied())
            .collect();
        let scope: Option<std::collections::HashSet<i64>> =
            (n_scope > 0).then(|| bytes(scope_cards, n_scope).iter().copied().collect());
        let ms = |key: &str| req.get(key).and_then(Value::as_i64);
        Ok(calibration::report(
            &samples,
            &rwkv,
            calibration::Filter {
                from: ms("from"),
                to: ms("to"),
                min_elapsed: req
                    .get("minElapsedDays")
                    .and_then(Value::as_i64)
                    .unwrap_or(1),
                scope: scope.as_ref(),
            },
        ))
    }));
    respond(outcome.unwrap_or_else(|_| Err("panic in fushi_fsrs".into())))
}

/// 批量可提取度：同一组参数下一次算完一整批卡（统计页）。
///
/// 逐张走 [ffsrs_call] 时，每张卡都要做一遍请求编码与参数解析，这部分开销占了大头
/// （2 万张卡约 0.5 s）。这里参数只解析一次、模型只建一次，卡片数据走 f32 数组。
///
/// - `model`：`{"algorithm", "params"}` JSON，字段含义同 [ffsrs_call]；
/// - `s` / `d` / `elapsed`：长度为 `n` 的 f32 数组（stability、difficulty、距上次复习的小数天）；
/// - `sf`：FSRS-7 快速稳定性分量，长度 `n`；可为空指针，等同于逐张取 `s`；
/// - `out`：调用方分配、长度 `n` 的 f32 数组，逐张写入结果。
///
/// 返回 `{"ok": n}` 或 `{"error": "…"}`，必须用 [ffsrs_free_string] 释放；出错时 `out` 的内容未定义。
/// 结果与逐张调 `retrievability` op 逐位一致。
#[no_mangle]
pub extern "C" fn ffsrs_retrievability_batch(
    model: *const c_char,
    s: *const f32,
    d: *const f32,
    sf: *const f32,
    elapsed: *const f32,
    n: usize,
    out: *mut f32,
) -> *mut c_char {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Value, String> {
        let req = read_request(model)?;
        let algorithm = Algorithm::parse(str_field(&req, "algorithm")?)?;
        let model = build_model(algorithm, req.get("params"))?;
        if n == 0 {
            return Ok(json!(0));
        }
        if s.is_null() || d.is_null() || elapsed.is_null() || out.is_null() {
            return Err("null buffer".into());
        }
        let (s, d, elapsed, out) = unsafe {
            (
                std::slice::from_raw_parts(s, n),
                std::slice::from_raw_parts(d, n),
                std::slice::from_raw_parts(elapsed, n),
                std::slice::from_raw_parts_mut(out, n),
            )
        };
        let sf = (!sf.is_null()).then(|| unsafe { std::slice::from_raw_parts(sf, n) });
        for i in 0..n {
            let memory = Memory {
                s: s[i],
                d: d[i],
                sf: sf.map(|v| v[i]),
            };
            out[i] = model.current_retrievability(memory.to_fsrs(), elapsed[i]);
        }
        Ok(json!(n))
    }));
    respond(outcome.unwrap_or_else(|_| Err("panic in fushi_fsrs".into())))
}

/// 释放 [ffsrs_call] / [ffsrs_fit] 返回的字符串。
#[no_mangle]
pub extern "C" fn ffsrs_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe { drop(CString::from_raw(ptr)) };
    }
}

/// zstd 解码（.apkg 新格式）。成功返回新分配的缓冲区并写 `out_len`；失败返回空指针。
/// 返回的缓冲区必须用 [ffsrs_free_bytes] 释放。
#[no_mangle]
pub extern "C" fn ffsrs_zstd_decompress(
    data: *const u8,
    len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Option<Vec<u8>> {
        if data.is_null() || out_len.is_null() {
            return None;
        }
        let input = unsafe { std::slice::from_raw_parts(data, len) };
        zstd_decompress(input).ok()
    }));
    match outcome.ok().flatten() {
        Some(bytes) => {
            let boxed = bytes.into_boxed_slice();
            unsafe { *out_len = boxed.len() };
            Box::into_raw(boxed) as *mut u8
        }
        None => std::ptr::null_mut(),
    }
}

pub fn zstd_decompress(input: &[u8]) -> Result<Vec<u8>, String> {
    let mut decoder = ruzstd::decoding::StreamingDecoder::new(input).map_err(|e| e.to_string())?;
    let mut out = Vec::new();
    decoder.read_to_end(&mut out).map_err(|e| e.to_string())?;
    Ok(out)
}

/// [ffsrs_zstd_decompress_file] 的返回码。
pub const ZSTD_FILE_OK: i32 = 0;
pub const ZSTD_FILE_BAD_ARGS: i32 = 1;
pub const ZSTD_FILE_IO: i32 = 2;
pub const ZSTD_FILE_CORRUPT: i32 = 3;
pub const ZSTD_FILE_PANIC: i32 = 4;

/// zstd 文件到文件流式解码（.apkg 新格式的 collection.anki21b）：一次调用解完整个文件，
/// 内存峰值是解码窗口 + 读写缓冲，不随文件大小增长（[ffsrs_zstd_decompress] 要把输入与
/// 整个输出都放进内存）。两个路径都是 UTF-8、NUL 结尾；输出文件已存在则覆盖。
/// 返回 `ZSTD_FILE_*`；失败时输出文件可能残留半截内容，由调用方删除。
#[no_mangle]
pub extern "C" fn ffsrs_zstd_decompress_file(
    in_path: *const c_char,
    out_path: *const c_char,
) -> i32 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> i32 {
        if in_path.is_null() || out_path.is_null() {
            return ZSTD_FILE_BAD_ARGS;
        }
        let (Ok(input), Ok(output)) = (
            unsafe { CStr::from_ptr(in_path) }.to_str(),
            unsafe { CStr::from_ptr(out_path) }.to_str(),
        ) else {
            return ZSTD_FILE_BAD_ARGS;
        };
        match zstd_decompress_file(input, output) {
            Ok(()) => ZSTD_FILE_OK,
            Err(ZstdFileError::Io(_)) => ZSTD_FILE_IO,
            Err(ZstdFileError::Corrupt(_)) => ZSTD_FILE_CORRUPT,
        }
    }));
    outcome.unwrap_or(ZSTD_FILE_PANIC)
}

#[derive(Debug)]
pub enum ZstdFileError {
    Io(std::io::Error),
    Corrupt(String),
}

pub fn zstd_decompress_file(input: &str, output: &str) -> Result<(), ZstdFileError> {
    use std::io::{BufReader, BufWriter, ErrorKind, Write};
    let reader = BufReader::with_capacity(
        1 << 20,
        std::fs::File::open(input).map_err(ZstdFileError::Io)?,
    );
    let mut decoder = ruzstd::decoding::StreamingDecoder::new(reader)
        .map_err(|e| ZstdFileError::Corrupt(e.to_string()))?;
    let mut writer = BufWriter::with_capacity(
        1 << 20,
        std::fs::File::create(output).map_err(ZstdFileError::Io)?,
    );
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = match decoder.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == ErrorKind::Interrupted => continue,
            // 读源文件本身的 IO 错误也经 decoder 冒上来；文件已成功打开，读失败按数据非法处理
            // （截断 / 损坏的帧是这里最常见的原因）。
            Err(e) => return Err(ZstdFileError::Corrupt(e.to_string())),
        };
        writer.write_all(&buf[..n]).map_err(ZstdFileError::Io)?;
    }
    writer.flush().map_err(ZstdFileError::Io)?;
    Ok(())
}

/// 释放 [ffsrs_zstd_decompress] 返回的缓冲区。
#[no_mangle]
pub extern "C" fn ffsrs_free_bytes(ptr: *mut u8, len: usize) {
    if !ptr.is_null() {
        unsafe { drop(Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len))) };
    }
}

// ---------------------------------------------------------------- 捐赠内容加密（donation_seal.rs）

/// [ffsrs_age_encrypt] 的状态码（写进 `status`）。
pub const AGE_ENCRYPT_OK: i32 = 0;
pub const AGE_ENCRYPT_BAD_ARGS: i32 = 1;
pub const AGE_ENCRYPT_BAD_RECIPIENT: i32 = 2;
pub const AGE_ENCRYPT_FAILED: i32 = 3;
pub const AGE_ENCRYPT_PANIC: i32 = 4;

/// 把 `data[..len]` 加密成 age 文件（`age-encryption.org/v1`），收件人是 `recipient`（UTF-8、NUL 结尾的
/// 原生后量子混合公钥 `age1pq1…`；X25519 / 插件等其他收件人回 `AGE_ENCRYPT_BAD_RECIPIENT`）。成功回密文缓冲（长度写进 `out_len`，用 [ffsrs_free_bytes] 释放）、`status` 写
/// `AGE_ENCRYPT_OK`；失败回空指针、`status` 写原因（`AGE_ENCRYPT_*`）。`status` / `out_len` 不能为空。
#[no_mangle]
pub extern "C" fn ffsrs_age_encrypt(
    recipient: *const c_char,
    data: *const u8,
    len: usize,
    out_len: *mut usize,
    status: *mut i32,
) -> *mut u8 {
    if status.is_null() {
        return std::ptr::null_mut();
    }
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, i32> {
        if recipient.is_null() || out_len.is_null() || (data.is_null() && len > 0) {
            return Err(AGE_ENCRYPT_BAD_ARGS);
        }
        let r = unsafe { CStr::from_ptr(recipient) }
            .to_str()
            .map_err(|_| AGE_ENCRYPT_BAD_RECIPIENT)?;
        let plain: &[u8] = if len == 0 {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(data, len) }
        };
        donation_seal::seal(r, plain).map_err(|e| match e {
            donation_seal::SealError::BadRecipient(_) => AGE_ENCRYPT_BAD_RECIPIENT,
            donation_seal::SealError::Encrypt(_) => AGE_ENCRYPT_FAILED,
        })
    }));
    match outcome {
        Ok(Ok(bytes)) => {
            let boxed = bytes.into_boxed_slice();
            unsafe {
                *out_len = boxed.len();
                *status = AGE_ENCRYPT_OK;
            }
            Box::into_raw(boxed) as *mut u8
        }
        Ok(Err(code)) => {
            unsafe { *status = code };
            std::ptr::null_mut()
        }
        Err(_) => {
            unsafe { *status = AGE_ENCRYPT_PANIC };
            std::ptr::null_mut()
        }
    }
}

// ---------------------------------------------------------------- Anki 搜索（search.rs）

fn set_error(error_out: *mut *mut c_char, message: &str) {
    if !error_out.is_null() {
        let text = CString::new(message.replace('\0', " ")).unwrap_or_default();
        unsafe { *error_out = text.into_raw() };
    }
}

fn bytes<'a, T>(ptr: *const T, n: usize) -> &'a [T] {
    if n == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(ptr, n) }
    }
}

/// AnkiConnect 查重的首字段规范形（样式去重 → 去 HTML → trim），批量：输入第 i 个串 =
/// `text[offs[i]..offs[i+1]]`（`offs` 长 n+1）。成功返回 `[u32 LE 偏移 × (n+1)][UTF-8 结果]`
/// 并写 `out_len`，用 [ffsrs_free_bytes] 释放；失败返回空指针。
#[no_mangle]
pub extern "C" fn ffsrs_search_dupe_norm_batch(
    text: *const u8,
    text_len: usize,
    offs: *const u32,
    n: usize,
    out_len: *mut usize,
) -> *mut u8 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Option<Vec<u8>> {
        if (text.is_null() && text_len > 0) || offs.is_null() || out_len.is_null() {
            return None;
        }
        let text: &[u8] = if text_len == 0 {
            &[]
        } else {
            unsafe { std::slice::from_raw_parts(text, text_len) }
        };
        let text = std::str::from_utf8(text).ok()?;
        let offs = unsafe { std::slice::from_raw_parts(offs, n + 1) };
        let mut header = Vec::with_capacity((n + 1) * 4);
        let mut body = String::new();
        header.extend_from_slice(&0u32.to_le_bytes());
        for w in offs.windows(2) {
            let (a, b) = (w[0] as usize, w[1] as usize);
            if a > b || !text.is_char_boundary(a) || !text.is_char_boundary(b) || b > text.len() {
                return None;
            }
            body.push_str(&search::dupe_norm(&text[a..b]));
            header.extend_from_slice(&u32::try_from(body.len()).ok()?.to_le_bytes());
        }
        header.extend_from_slice(body.as_bytes());
        Some(header)
    }));
    match outcome.ok().flatten() {
        Some(bytes) => {
            let boxed = bytes.into_boxed_slice();
            unsafe { *out_len = boxed.len() };
            Box::into_raw(boxed) as *mut u8
        }
        None => std::ptr::null_mut(),
    }
}

// ---------------------------------------------------------------- 卡片历史（history.rs）

/// 把成功的字节结果交给调用方（[ffsrs_free_bytes] 释放），失败写错误串（[ffsrs_free_string] 释放）。
fn bytes_out(
    outcome: std::thread::Result<Result<Vec<u8>, String>>,
    out_len: *mut usize,
    error_out: *mut *mut c_char,
) -> *mut u8 {
    match outcome {
        Ok(Ok(bytes)) => {
            let boxed = bytes.into_boxed_slice();
            unsafe { *out_len = boxed.len() };
            Box::into_raw(boxed) as *mut u8
        }
        Ok(Err(e)) => {
            set_error(error_out, &e);
            std::ptr::null_mut()
        }
        Err(_) => {
            set_error(error_out, "panic in fushi_fsrs");
            std::ptr::null_mut()
        }
    }
}

unsafe fn raw_slice<'a, T>(ptr: *const T, len: usize) -> &'a [T] {
    if len == 0 {
        &[]
    } else {
        unsafe { std::slice::from_raw_parts(ptr, len) }
    }
}

/// 一批卡片历史（落库 JSON 原文）的当前状态，布局见 [history::states_from_json]。
/// `offs` 长 `n_logs + 1`，`servers` 长 `n_logs`，`groups` 长 `n_groups + 1`。
/// 成功返回缓冲区并写 `out_len`（[ffsrs_free_bytes] 释放）；失败返回空指针并写 `error_out`。
#[no_mangle]
pub extern "C" fn ffsrs_history_states(
    text: *const u8,
    text_len: usize,
    offs: *const u32,
    servers: *const i64,
    n_logs: usize,
    groups: *const u32,
    n_groups: usize,
    out_len: *mut usize,
    error_out: *mut *mut c_char,
) -> *mut u8 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, String> {
        if out_len.is_null()
            || offs.is_null()
            || groups.is_null()
            || (text.is_null() && text_len > 0)
            || (servers.is_null() && n_logs > 0)
        {
            return Err("null argument".to_owned());
        }
        let (text, offs, servers, groups) = unsafe {
            (
                raw_slice(text, text_len),
                raw_slice(offs, n_logs + 1),
                raw_slice(servers, n_logs),
                raw_slice(groups, n_groups + 1),
            )
        };
        history::states_from_json(text, offs, servers, groups)
    }));
    bytes_out(outcome, out_len, error_out)
}

/// 一批卡片历史（列模式）的选取，布局见 [history::select_columns]。`ints` 长
/// `n_logs × COLUMN_WORDS`，`offs` 长 `COLUMN_STRINGS·n_logs + 1`，`groups` 长 `n_groups + 1`。
/// 成功返回缓冲区并写 `out_len`（[ffsrs_free_bytes] 释放）；失败返回空指针并写 `error_out`。
#[no_mangle]
pub extern "C" fn ffsrs_history_select(
    ints: *const i64,
    n_logs: usize,
    text: *const u8,
    text_len: usize,
    offs: *const u32,
    groups: *const u32,
    n_groups: usize,
    out_len: *mut usize,
    error_out: *mut *mut c_char,
) -> *mut u8 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, String> {
        if out_len.is_null()
            || offs.is_null()
            || groups.is_null()
            || (text.is_null() && text_len > 0)
            || (ints.is_null() && n_logs > 0)
        {
            return Err("null argument".to_owned());
        }
        let (ints, text, offs, groups) = unsafe {
            (
                raw_slice(ints, n_logs * history::COLUMN_WORDS),
                raw_slice(text, text_len),
                raw_slice(offs, history::COLUMN_STRINGS * n_logs + 1),
                raw_slice(groups, n_groups + 1),
            )
        };
        history::select_columns(ints, text, offs, groups)
    }));
    bytes_out(outcome, out_len, error_out)
}

/// 记忆状态输入（列模式，排程用），布局见 [projection::memory_input_columns] / [projection::encode_memory_input]。
/// `ints` 长 `n_logs × MEMORY_COLUMN_WORDS`（一份历史的有效日志，已排序）；`alg` 0 fsrs6 / 1 fsrs7 / 2 rwkv。
/// 成功返回缓冲区并写 `out_len`（[ffsrs_free_bytes] 释放）；失败返回空指针并写 `error_out`。
#[no_mangle]
pub extern "C" fn ffsrs_memory_input(
    ints: *const i64,
    n_logs: usize,
    alg: i32,
    utc_offset_min: i32,
    rollover_hour: i32,
    out_len: *mut usize,
    error_out: *mut *mut c_char,
) -> *mut u8 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, String> {
        if out_len.is_null() || (ints.is_null() && n_logs > 0) {
            return Err("null argument".to_owned());
        }
        let ints = unsafe { raw_slice(ints, n_logs * projection::MEMORY_COLUMN_WORDS) };
        let day = projection::Day {
            utc_offset_min: utc_offset_min.into(),
            rollover_hour: rollover_hour.into(),
        };
        let m =
            projection::memory_input_columns(ints, projection::Alg::from_code(alg.into())?, &day)?;
        Ok(projection::encode_memory_input(&m))
    }));
    bytes_out(outcome, out_len, error_out)
}

/// RWKV「此刻」行（ease 0），布局见 [projection::rwkv_now_rows]：`ints` 长 `n_rows × NOW_ROW_WORDS`，
/// 输出 `n_rows × 80` 字节（packages/fushi_rwkv `RwkvRows.fromBytes`）。释放规则同上。
#[no_mangle]
pub extern "C" fn ffsrs_rwkv_now_rows(
    ints: *const i64,
    n_rows: usize,
    utc_offset_min: i32,
    rollover_hour: i32,
    out_len: *mut usize,
    error_out: *mut *mut c_char,
) -> *mut u8 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, String> {
        if out_len.is_null() || (ints.is_null() && n_rows > 0) {
            return Err("null argument".to_owned());
        }
        let ints = unsafe { raw_slice(ints, n_rows * projection::NOW_ROW_WORDS) };
        let day = projection::Day {
            utc_offset_min: utc_offset_min.into(),
            rollover_hour: rollover_hour.into(),
        };
        projection::rwkv_now_rows(ints, &day)
    }));
    bytes_out(outcome, out_len, error_out)
}

/// Anki 导入器入库前判重，布局见 [history::import_equivalent_any]。`offs` 长 `n_logs + 1`，
/// `groups` 长 `n_groups + 1`。成功返回每组一个字节的缓冲区（[ffsrs_free_bytes] 释放）。
#[no_mangle]
pub extern "C" fn ffsrs_import_equivalent(
    text: *const u8,
    text_len: usize,
    offs: *const u32,
    n_logs: usize,
    groups: *const u32,
    n_groups: usize,
    out_len: *mut usize,
    error_out: *mut *mut c_char,
) -> *mut u8 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, String> {
        if out_len.is_null()
            || offs.is_null()
            || groups.is_null()
            || (text.is_null() && text_len > 0)
        {
            return Err("null argument".to_owned());
        }
        let (text, offs, groups) = unsafe {
            (
                raw_slice(text, text_len),
                raw_slice(offs, n_logs + 1),
                raw_slice(groups, n_groups + 1),
            )
        };
        history::import_equivalent_any(text, offs, groups)
    }));
    bytes_out(outcome, out_len, error_out)
}

// ---------------------------------------------------------------- 字段寄存器（registers.rs）

/// 一批实体的寄存器与物化视图，布局见 [registers::materialize]。`header` 是组描述 JSON，
/// `offs` 长 `n_items + 1`，`servers` 长 `n_items`。成功返回 JSON 结果（UTF-8，[ffsrs_free_bytes] 释放）；
/// 失败返回空指针并写 `error_out`。
#[no_mangle]
pub extern "C" fn ffsrs_materialize(
    header: *const u8,
    header_len: usize,
    text: *const u8,
    text_len: usize,
    offs: *const u32,
    servers: *const i64,
    n_items: usize,
    out_len: *mut usize,
    error_out: *mut *mut c_char,
) -> *mut u8 {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<Vec<u8>, String> {
        if out_len.is_null()
            || offs.is_null()
            || header.is_null()
            || (text.is_null() && text_len > 0)
            || (servers.is_null() && n_items > 0)
        {
            return Err("null argument".to_owned());
        }
        let (header, text, offs, servers) = unsafe {
            (
                raw_slice(header, header_len),
                raw_slice(text, text_len),
                raw_slice(offs, n_items + 1),
                raw_slice(servers, n_items),
            )
        };
        registers::materialize(header, text, offs, servers)
    }));
    bytes_out(outcome, out_len, error_out)
}

#[no_mangle]
pub extern "C" fn ffsrs_abi_version() -> i32 {
    ABI_VERSION
}

/// 自本次开机以来的毫秒，含睡眠（见 boot_clock.rs）；取不到返回 -1（Dart 侧当错误抛出）。
#[no_mangle]
pub extern "C" fn ffsrs_boot_time_ms() -> i64 {
    boot_clock::boot_time_ms().unwrap_or(-1)
}

/// [path]（UTF-8、NUL 结尾）所在卷对本进程可用的字节数；路径不是目录时看它的上级目录。取不到（空指针、
/// 非 UTF-8、路径不存在、平台不支持、panic）返回 -1，调用方当「不知道」处理。超过 `i64::MAX` 的封顶。
///
/// # Safety
/// `path` 为空指针，或指向调用期间有效、NUL 结尾的 C 字符串。
#[no_mangle]
pub unsafe extern "C" fn ffsrs_volume_free_bytes(path: *const c_char) -> i64 {
    catch_unwind(AssertUnwindSafe(|| unsafe { volume_free_bytes_raw(path) })).unwrap_or(-1)
}

/// # Safety
/// 同 [ffsrs_volume_free_bytes]。
unsafe fn volume_free_bytes_raw(path: *const c_char) -> i64 {
    let Some(path) = (unsafe { volume_path_arg(path) }) else {
        return -1;
    };
    match store::compact::free_bytes(path) {
        Some(free) => i64::try_from(free).unwrap_or(i64::MAX),
        None => -1,
    }
}

/// C 字符串参数 → 路径；空指针 / 非 UTF-8 / 空串为 None。
///
/// # Safety
/// `path` 为空指针，或指向在 `'a` 内有效、NUL 结尾的 C 字符串。
unsafe fn volume_path_arg<'a>(path: *const c_char) -> Option<&'a std::path::Path> {
    if path.is_null() {
        return None;
    }
    let text = unsafe { CStr::from_ptr(path) }.to_str().ok()?;
    (!text.is_empty()).then(|| std::path::Path::new(text))
}

/// [path]（UTF-8、NUL 结尾）所在卷的身份写进 `*out`，返回 1；取不到（空指针、路径不存在、平台不支持、panic）返回
/// 0、不写 `*out`。同一个卷恒等、不同的卷不等（POSIX `st_dev`；Windows 卷根路径 + 卷序列号），只在本次开机内
/// 比较有意义，不要存盘。
///
/// # Safety
/// `path` 为空指针，或指向调用期间有效、NUL 结尾的 C 字符串；`out` 为空指针，或指向可写的 `u64`。
#[no_mangle]
pub unsafe extern "C" fn ffsrs_volume_id(path: *const c_char, out: *mut u64) -> i32 {
    catch_unwind(AssertUnwindSafe(|| {
        if out.is_null() {
            return 0;
        }
        match unsafe { volume_path_arg(path) }.and_then(store::compact::volume_id) {
            Some(id) => {
                unsafe { *out = id };
                1
            }
            None => 0,
        }
    }))
    .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 卷可用空间的 C ABI：真实目录 / 文件取得到正数，空指针 / 空串 / 不存在的路径一律 -1。
    #[test]
    fn volume_free_bytes_abi() {
        let dir = std::env::temp_dir().join(format!("ffsrs-volfree-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("f.bin");
        std::fs::write(&file, b"x").unwrap();
        let c_dir = CString::new(dir.to_str().unwrap()).unwrap();
        let c_file = CString::new(file.to_str().unwrap()).unwrap();
        assert!(unsafe { ffsrs_volume_free_bytes(c_dir.as_ptr()) } > 0);
        assert!(unsafe { ffsrs_volume_free_bytes(c_file.as_ptr()) } > 0);
        assert_eq!(unsafe { ffsrs_volume_free_bytes(std::ptr::null()) }, -1);
        let empty = CString::new("").unwrap();
        assert_eq!(unsafe { ffsrs_volume_free_bytes(empty.as_ptr()) }, -1);
        let missing = CString::new(dir.join("no").join("such").to_str().unwrap()).unwrap();
        assert_eq!(unsafe { ffsrs_volume_free_bytes(missing.as_ptr()) }, -1);

        // 卷身份：目录与它里面的文件同一个卷；取不到的一律 0、不写出参。
        let (mut a, mut b) = (0u64, 0u64);
        assert_eq!(unsafe { ffsrs_volume_id(c_dir.as_ptr(), &mut a) }, 1);
        assert_eq!(unsafe { ffsrs_volume_id(c_file.as_ptr(), &mut b) }, 1);
        assert_eq!(a, b);
        let mut untouched = 7u64;
        assert_eq!(
            unsafe { ffsrs_volume_id(missing.as_ptr(), &mut untouched) },
            0
        );
        assert_eq!(
            unsafe { ffsrs_volume_id(std::ptr::null(), &mut untouched) },
            0
        );
        assert_eq!(
            unsafe { ffsrs_volume_id(c_dir.as_ptr(), std::ptr::null_mut()) },
            0
        );
        assert_eq!(untouched, 7);
        let _ = std::fs::remove_dir_all(&dir);
    }

    fn call(req: Value) -> Value {
        let c = CString::new(req.to_string()).unwrap();
        let out = ffsrs_call(c.as_ptr());
        let text = unsafe { CStr::from_ptr(out) }.to_str().unwrap().to_string();
        ffsrs_free_string(out);
        serde_json::from_str(&text).unwrap()
    }

    #[test]
    fn version_lists_current_and_superseded_fsrs_revs() {
        let v = call(json!({"op":"version"}));
        assert_eq!(v["ok"]["fsrsRev"], FSRS_RS_REV);
        let known: Vec<&str> = v["ok"]["knownFsrsRevs"]
            .as_array()
            .unwrap()
            .iter()
            .map(|r| r.as_str().unwrap())
            .collect();
        assert_eq!(known[0], FSRS_RS_REV);
        // 发版前钉的 git rev 产出的参数组升级后仍认识（否则老用户的自动优化永久停掉）。
        assert!(known.contains(&"0a5737406a0c5c7a5259b144738cbe4a0b649d76"));
        let unique: std::collections::HashSet<&str> = known.iter().copied().collect();
        assert_eq!(unique.len(), known.len());
    }

    #[test]
    fn defaults_have_expected_lengths() {
        let v6 = call(json!({"op":"defaults","algorithm":"fsrs6"}));
        assert_eq!(v6["ok"]["count"], 21);
        let v7 = call(json!({"op":"defaults","algorithm":"fsrs7"}));
        assert_eq!(v7["ok"]["count"], 34);
    }

    #[test]
    fn rejects_wrong_param_count() {
        let r = call(json!({"op":"validate","algorithm":"fsrs7","params":[1.0,2.0]}));
        assert!(r.get("error").is_some());
        let six = call(json!({"op":"defaults","algorithm":"fsrs6"}));
        let r = call(json!({"op":"validate","algorithm":"fsrs7","params":six["ok"]["params"]}));
        assert!(
            r.get("error").is_some(),
            "fsrs6 params must not validate as fsrs7"
        );
    }

    #[test]
    fn retrievability_batch_matches_single_calls() {
        for alg in ["fsrs6", "fsrs7"] {
            let s: Vec<f32> = (0..200).map(|i| 0.5 + (i % 50) as f32 * 3.7).collect();
            let d: Vec<f32> = (0..200).map(|i| 1.0 + (i % 9) as f32).collect();
            let sf: Vec<f32> = s.iter().map(|v| v * 0.6).collect();
            let e: Vec<f32> = (0..200).map(|i| (i % 40) as f32 * 0.33).collect();
            let mut out = vec![0f32; s.len()];
            let model = CString::new(json!({"algorithm": alg}).to_string()).unwrap();
            let resp = ffsrs_retrievability_batch(
                model.as_ptr(),
                s.as_ptr(),
                d.as_ptr(),
                sf.as_ptr(),
                e.as_ptr(),
                s.len(),
                out.as_mut_ptr(),
            );
            let text = unsafe { CStr::from_ptr(resp) }
                .to_str()
                .unwrap()
                .to_string();
            ffsrs_free_string(resp);
            assert_eq!(text, format!("{{\"ok\":{}}}", s.len()), "{alg}");
            for i in 0..s.len() {
                let one = call(json!({"op":"retrievability","algorithm":alg,
                    "memory":{"s":s[i],"d":d[i],"sf":sf[i]},"elapsedDays":e[i]}));
                assert_eq!(one["ok"].as_f64().unwrap() as f32, out[i], "{alg} #{i}");
            }
        }
    }

    #[test]
    fn retrievability_batch_rejects_bad_input() {
        let mut out = [0f32; 1];
        let one = [1f32];
        let model = CString::new(json!({"algorithm":"fsrs7","params":[1.0]}).to_string()).unwrap();
        let resp = ffsrs_retrievability_batch(
            model.as_ptr(),
            one.as_ptr(),
            one.as_ptr(),
            std::ptr::null(),
            one.as_ptr(),
            1,
            out.as_mut_ptr(),
        );
        let text = unsafe { CStr::from_ptr(resp) }
            .to_str()
            .unwrap()
            .to_string();
        ffsrs_free_string(resp);
        assert!(text.contains("error"), "{text}");
        let model = CString::new(json!({"algorithm":"fsrs7"}).to_string()).unwrap();
        let resp = ffsrs_retrievability_batch(
            model.as_ptr(),
            std::ptr::null(),
            one.as_ptr(),
            std::ptr::null(),
            one.as_ptr(),
            1,
            out.as_mut_ptr(),
        );
        let text = unsafe { CStr::from_ptr(resp) }
            .to_str()
            .unwrap()
            .to_string();
        ffsrs_free_string(resp);
        assert!(text.contains("null buffer"), "{text}");
    }

    #[test]
    fn unknown_op_is_error_not_panic() {
        let r = call(json!({"op":"nope"}));
        assert!(r["error"].as_str().unwrap().contains("unknown op"));
    }

    /// 两张卡（3 次、2 次评分）、按时刻交错的三条训练条目。
    struct Packed {
        ratings: Vec<u8>,
        deltas: Vec<f32>,
        offsets: Vec<u32>,
        ids: Vec<i64>,
        item_cards: Vec<u32>,
        item_lengths: Vec<u32>,
    }

    fn packed() -> Packed {
        Packed {
            ratings: vec![3, 1, 4, 2, 3],
            deltas: vec![0.0, 1.5, 3.0, 0.0, 0.25],
            offsets: vec![0, 3, 5],
            ids: vec![11, 22],
            item_cards: vec![0, 1, 0],
            item_lengths: vec![2, 2, 3],
        }
    }

    fn fit(op: &str, p: &Packed) -> Value {
        let req = CString::new(json!({"op": op, "algorithm": "fsrs6"}).to_string()).unwrap();
        let out = ffsrs_fit(
            req.as_ptr(),
            p.ratings.as_ptr(),
            p.deltas.as_ptr(),
            p.ratings.len(),
            p.offsets.as_ptr(),
            p.ids.as_ptr(),
            p.offsets.len() - 1,
            p.item_cards.as_ptr(),
            p.item_lengths.as_ptr(),
            p.item_cards.len(),
            std::ptr::null(),
            std::ptr::null(),
        );
        let text = unsafe { CStr::from_ptr(out) }.to_str().unwrap().to_string();
        ffsrs_free_string(out);
        serde_json::from_str(&text).unwrap()
    }

    #[test]
    fn training_set_expands_prefixes_in_item_order() {
        let p = packed();
        let set = TrainingSet {
            ratings: &p.ratings,
            delta_days: &p.deltas,
            card_offsets: &p.offsets,
            card_ids: Some(&p.ids),
            item_cards: &p.item_cards,
            item_lengths: &p.item_lengths,
        };
        set.validate().unwrap();
        let (items, ids) = set.expand(true);
        let flat: Vec<Vec<(u32, f32)>> = items
            .iter()
            .map(|i| i.reviews.iter().map(|r| (r.rating, r.delta_t)).collect())
            .collect();
        assert_eq!(
            flat,
            vec![
                vec![(3, 0.0), (1, 1.5)],
                vec![(2, 0.0), (3, 0.25)],
                vec![(3, 0.0), (1, 1.5), (4, 3.0)],
            ]
        );
        assert_eq!(ids, Some(vec![11, 22, 11]));
        assert_eq!(set.expand(false).1, None);
    }

    #[test]
    fn fit_rejects_malformed_training_sets() {
        let mut p = packed();
        p.item_lengths[1] = 3; // 卡 1 只有 2 次评分
        assert!(
            fit("evaluate", &p)["error"]
                .as_str()
                .unwrap()
                .contains("prefix length")
        );
        let mut p = packed();
        p.item_cards[0] = 2;
        assert!(
            fit("evaluate", &p)["error"]
                .as_str()
                .unwrap()
                .contains("out of range")
        );
        let mut p = packed();
        p.offsets[2] = 4;
        assert!(
            fit("evaluate", &p)["error"]
                .as_str()
                .unwrap()
                .contains("cover")
        );
        assert!(
            fit("nope", &packed())["error"]
                .as_str()
                .unwrap()
                .contains("unknown fit op")
        );
        // 数据太少：fsrs-rs 报错或给默认参数，但都不越过 FFI 边界 panic。
        let r = fit("compute_parameters", &packed());
        assert!(r.get("ok").is_some() || r.get("error").is_some());
    }

    #[test]
    fn zstd_roundtrip() {
        let payload: Vec<u8> = (0..50_000u32)
            .flat_map(|i| (i % 251).to_le_bytes())
            .collect();
        let frame = ruzstd::encoding::compress_to_vec(
            payload.as_slice(),
            ruzstd::encoding::CompressionLevel::Fastest,
        );
        assert!(frame.len() < payload.len());
        let mut out_len = 0usize;
        let ptr = ffsrs_zstd_decompress(frame.as_ptr(), frame.len(), &mut out_len);
        assert!(!ptr.is_null());
        let out = unsafe { std::slice::from_raw_parts(ptr, out_len) }.to_vec();
        ffsrs_free_bytes(ptr, out_len);
        assert_eq!(out, payload);
        // 损坏的帧返回空指针，不 panic。
        let bad = [0x28u8, 0xb5, 0x2f, 0xfd, 0xff];
        assert!(ffsrs_zstd_decompress(bad.as_ptr(), bad.len(), &mut out_len).is_null());
    }

    #[test]
    fn age_encrypt_c_entry_round_trips_and_reports_bad_recipients() {
        use std::io::Read as _;
        let id = age::pq::Identity::generate();
        let recipient = CString::new(id.to_public().to_string()).unwrap();
        let plain = b"fushi donation content".repeat(5000);
        let (mut out_len, mut status) = (0usize, -1i32);
        let ptr = ffsrs_age_encrypt(
            recipient.as_ptr(),
            plain.as_ptr(),
            plain.len(),
            &mut out_len,
            &mut status,
        );
        assert_eq!(status, AGE_ENCRYPT_OK);
        assert!(!ptr.is_null());
        let sealed = unsafe { std::slice::from_raw_parts(ptr, out_len) }.to_vec();
        ffsrs_free_bytes(ptr, out_len);
        let mut opened = Vec::new();
        age::Decryptor::new(&sealed[..])
            .unwrap()
            .decrypt(std::iter::once(&id as &dyn age::Identity))
            .unwrap()
            .read_to_end(&mut opened)
            .unwrap();
        assert_eq!(opened, plain);

        // 空明文（空指针 + 长度 0）合法。
        let ptr = ffsrs_age_encrypt(
            recipient.as_ptr(),
            std::ptr::null(),
            0,
            &mut out_len,
            &mut status,
        );
        assert_eq!(status, AGE_ENCRYPT_OK);
        ffsrs_free_bytes(ptr, out_len);

        // 非法串与合法但非后量子的 X25519 公钥（age 规范示例）都回 BAD_RECIPIENT。
        for bad in [
            "age1nope",
            "age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p",
        ] {
            let bad = CString::new(bad).unwrap();
            let ptr = ffsrs_age_encrypt(
                bad.as_ptr(),
                plain.as_ptr(),
                plain.len(),
                &mut out_len,
                &mut status,
            );
            assert!(ptr.is_null());
            assert_eq!(status, AGE_ENCRYPT_BAD_RECIPIENT);
        }

        let ptr = ffsrs_age_encrypt(
            std::ptr::null(),
            plain.as_ptr(),
            plain.len(),
            &mut out_len,
            &mut status,
        );
        assert!(ptr.is_null());
        assert_eq!(status, AGE_ENCRYPT_BAD_ARGS);
        let ptr = ffsrs_age_encrypt(
            recipient.as_ptr(),
            std::ptr::null(),
            3,
            &mut out_len,
            &mut status,
        );
        assert!(ptr.is_null());
        assert_eq!(status, AGE_ENCRYPT_BAD_ARGS);
    }

    #[test]
    fn zstd_file_roundtrip() {
        // 多个读块（> 1 MB 缓冲）+ 能压缩的内容，与 ffsrs_zstd_decompress 结果逐字节相同。
        let payload: Vec<u8> = (0..1_500_000u32)
            .flat_map(|i| (i % 4093).to_le_bytes())
            .collect();
        let frame = ruzstd::encoding::compress_to_vec(
            payload.as_slice(),
            ruzstd::encoding::CompressionLevel::Fastest,
        );
        let dir = std::env::temp_dir().join(format!("ffsrs_zstd_{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let src = dir.join("in.zst");
        let dst = dir.join("out.bin");
        std::fs::write(&src, &frame).unwrap();
        let c = |p: &std::path::Path| CString::new(p.to_str().unwrap()).unwrap();
        assert_eq!(
            ffsrs_zstd_decompress_file(c(&src).as_ptr(), c(&dst).as_ptr()),
            ZSTD_FILE_OK
        );
        assert_eq!(std::fs::read(&dst).unwrap(), payload);

        // 截断的帧：数据非法，不 panic。
        std::fs::write(&src, &frame[..frame.len() / 2]).unwrap();
        assert_eq!(
            ffsrs_zstd_decompress_file(c(&src).as_ptr(), c(&dst).as_ptr()),
            ZSTD_FILE_CORRUPT
        );
        // 不是 zstd。
        std::fs::write(&src, b"SQLite format 3\0").unwrap();
        assert_eq!(
            ffsrs_zstd_decompress_file(c(&src).as_ptr(), c(&dst).as_ptr()),
            ZSTD_FILE_CORRUPT
        );
        // 源文件不存在。
        assert_eq!(
            ffsrs_zstd_decompress_file(c(&dir.join("missing")).as_ptr(), c(&dst).as_ptr()),
            ZSTD_FILE_IO
        );
        assert_eq!(
            ffsrs_zstd_decompress_file(std::ptr::null(), c(&dst).as_ptr()),
            ZSTD_FILE_BAD_ARGS
        );
        let _ = std::fs::remove_dir_all(&dir);
    }
}
