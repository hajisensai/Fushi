//! FSRS 训练集：参数优化、评估、留出预测与校准图共用的一份打包数据，**留在内核里**，调用方只拿句柄。
//!
//! 两个来源：复习库按牌组直接选出（`ffsrs_store_training_set`，store/ffi.rs），或调用方给现成的列（[ffsrs_training_set_new]）。
//! 用句柄调 `ffsrs_fit` / `ffsrs_predict_tss`；要看里面的数据用 [ffsrs_training_set_view] 借指针；用完
//! [ffsrs_training_set_free]。句柄与复习库无关：选完之后关库不影响它。

use std::ffi::c_char;
use std::panic::{AssertUnwindSafe, catch_unwind};

use fsrs::{FSRSItem, FSRSReview};

use crate::{bytes, error_text};

/// 打包形态（BUG-3745）。
///
/// 每张卡只有一份完整历史（`ratings` / `delta_days` 按 `card_offsets` 切段），外加按评分时刻排好序的训练条目
/// `(item_cards[i], item_lengths[i])`：第 i 条 = 卡 `item_cards[i]` 的前 `item_lengths[i]` 次评分（同一时刻按卡的次序、再按
/// 评分先后）。fsrs-rs 的 API 收 `Vec<FSRSItem>`（每条自带一份前缀），前缀在 [TrainingSet::expand] 展开：常驻的只有
/// O(总评分数)，展开后的 O(Σ 前缀长度) 只存在于一次调用期间。
#[derive(Debug, Default, PartialEq)]
pub struct TrainingSet {
    pub ratings: Vec<u8>,
    pub delta_days: Vec<f32>,
    pub card_offsets: Vec<u32>,
    /// 每张卡的数字 ID（空 = 没给）；按条目展开成 fsrs-rs 要的「与 train_set 对齐的 card_ids」。
    pub card_ids: Vec<i64>,
    pub item_cards: Vec<u32>,
    pub item_lengths: Vec<u32>,
    /// 校准图的条目列（选取时要了才有，否则空）：目标评分的时刻、它的复习日志数字 ID（与 RWKV 回放行的标签同一个：
    /// `schema::anki_numeric_id`）、距上一次评分的复习日天数、卡的数字 ID、记住了没有（评分 > 1 = 1）。
    pub ats: Vec<i64>,
    pub tags: Vec<i64>,
    pub elapsed: Vec<i64>,
    pub sample_cards: Vec<i64>,
    pub actual: Vec<i64>,
}

impl TrainingSet {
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
        for (&card, &len) in self.item_cards.iter().zip(&self.item_lengths) {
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

    /// 展开成 fsrs-rs 的条目（顺序 = 输入顺序，即按评分时刻）。
    pub(crate) fn expand(&self) -> Vec<FSRSItem> {
        self.item_cards
            .iter()
            .zip(&self.item_lengths)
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
            .collect()
    }

    /// 与 [TrainingSet::expand] 对齐的卡 ID；没给卡 ID = None。
    pub(crate) fn item_card_ids(&self) -> Option<Vec<i64>> {
        (!self.card_ids.is_empty()).then(|| {
            self.item_cards
                .iter()
                .map(|&c| self.card_ids[c as usize])
                .collect()
        })
    }
}

/// 句柄借出来用；空指针报错，一条条目都没有 = 数据不够。
pub(crate) fn non_empty<'a>(set: *const TrainingSet) -> Result<&'a TrainingSet, String> {
    if set.is_null() {
        return Err("null training set".into());
    }
    let set = unsafe { &*set };
    if set.item_cards.is_empty() {
        return Err("not enough data".into());
    }
    Ok(set)
}

/// 用现成的列建一份训练集（拷贝并整体校验）：`ratings` / `delta_days` 长 `n_reviews`，`card_offsets` 长 `n_cards + 1`，
/// `card_ids` 长 `n_cards`（可空），`item_cards` / `item_lengths` 长 `n_items`。列不合法 = 空指针 + `error_out`
/// （[crate::ffsrs_free_string] 释放）。用完 [ffsrs_training_set_free]。
#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub extern "C" fn ffsrs_training_set_new(
    ratings: *const u8,
    delta_days: *const f32,
    n_reviews: usize,
    card_offsets: *const u32,
    card_ids: *const i64,
    n_cards: usize,
    item_cards: *const u32,
    item_lengths: *const u32,
    n_items: usize,
    error_out: *mut *mut c_char,
) -> *mut TrainingSet {
    let outcome = catch_unwind(AssertUnwindSafe(|| -> Result<TrainingSet, String> {
        if card_offsets.is_null()
            || (n_items > 0 && (item_cards.is_null() || item_lengths.is_null()))
            || (n_reviews > 0 && (ratings.is_null() || delta_days.is_null()))
        {
            return Err("null buffer".into());
        }
        let set = TrainingSet {
            ratings: bytes(ratings, n_reviews).to_vec(),
            delta_days: bytes(delta_days, n_reviews).to_vec(),
            card_offsets: bytes(card_offsets, n_cards + 1).to_vec(),
            card_ids: if card_ids.is_null() {
                Vec::new()
            } else {
                bytes(card_ids, n_cards).to_vec()
            },
            item_cards: bytes(item_cards, n_items).to_vec(),
            item_lengths: bytes(item_lengths, n_items).to_vec(),
            ..TrainingSet::default()
        };
        set.validate()?;
        Ok(set)
    }));
    match outcome.unwrap_or_else(|_| Err("panic in fushi_fsrs".into())) {
        Ok(set) => Box::into_raw(Box::new(set)),
        Err(e) => {
            if !error_out.is_null() {
                unsafe { *error_out = error_text(&e) };
            }
            std::ptr::null_mut()
        }
    }
}

/// 释放训练集句柄（空指针无操作）。
#[no_mangle]
pub extern "C" fn ffsrs_training_set_free(set: *mut TrainingSet) {
    if !set.is_null() {
        drop(unsafe { Box::from_raw(set) });
    }
}

/// 借出各列的指针（到 [ffsrs_training_set_free] 为止有效；空列的指针不可解引用）。
///
/// `counts` 长 4：`[评审数, 卡数, 条目数, 校准条目数]`（最后一项是条目数或 0）。`columns` 长 11：`ratings(u8)`、
/// `delta_days(f32)`、`card_offsets(u32 × 卡数 + 1)`、`card_ids(i64，没给 = 空指针)`、`item_cards(u32)`、`item_lengths(u32)`，
/// 校准条目列 `ats(i64)`、`tags(i64)`、`elapsed(i64)`、`sample_cards(i64)`、`actual(i64)`。`columns` 可空（只要条数）。
#[no_mangle]
pub extern "C" fn ffsrs_training_set_view(
    set: *const TrainingSet,
    counts: *mut usize,
    columns: *mut usize,
) {
    if set.is_null() || counts.is_null() {
        return;
    }
    let s = unsafe { &*set };
    let n = [
        s.ratings.len(),
        s.card_offsets.len().saturating_sub(1),
        s.item_cards.len(),
        s.ats.len(),
    ];
    unsafe { std::slice::from_raw_parts_mut(counts, n.len()) }.copy_from_slice(&n);
    if columns.is_null() {
        return;
    }
    let ids = if s.card_ids.is_empty() {
        0
    } else {
        s.card_ids.as_ptr() as usize
    };
    let p = [
        s.ratings.as_ptr() as usize,
        s.delta_days.as_ptr() as usize,
        s.card_offsets.as_ptr() as usize,
        ids,
        s.item_cards.as_ptr() as usize,
        s.item_lengths.as_ptr() as usize,
        s.ats.as_ptr() as usize,
        s.tags.as_ptr() as usize,
        s.elapsed.as_ptr() as usize,
        s.sample_cards.as_ptr() as usize,
        s.actual.as_ptr() as usize,
    ];
    unsafe { std::slice::from_raw_parts_mut(columns, p.len()) }.copy_from_slice(&p);
}
