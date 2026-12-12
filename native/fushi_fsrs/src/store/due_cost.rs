//! 「做完今天的卡还要多久」：读 `due_cost {todayStart, to}` 的估算（两代读——新代 `gen4/cmd/reads.rs` 与协议 3 的对拍
//! 实现 `reads.rs`——只各自给一条按时刻倒序的作答行，取样与估算都在这里，只有这一份）。
//!
//! 结果是每张待复习卡做完的期望用时（毫秒），按卡所在的队列：`{new, learn, review, samples}`，整个 profile 一份
//! （`all`），每个顶层牌组再一份（`roots`：顶层牌组 ID → 同形状；只列取样里有作答的顶层牌组）。「做完还要多久」=
//! Σ 顶层牌组（新卡数 × `new` + 学习中卡数 × `learn` + 复习卡数 × `review`），顶层牌组的计数已含整棵子树；没有作答的
//! 顶层牌组用 `all`。不知道卡在哪个牌组的增量（小组件预排里陆续进入计数的学习卡）也用 `all`。
//!
//! # 取样
//!
//! 最近 [STUDY_DAYS] 个**有作答**的 SRS 日（含今天；AnkiDroid `Scheduler.eta` 看最近 10 个自然日——停了一阵子再
//! 回来时它就退回默认值，这里往回找到 10 个学过的日子为止）。用时已是计入用时（`history::counted_answer_ms`，单次
//! 封顶 60 秒）；用时为 0 的作答（不带用时的导入日志）不进平均用时，只进次数与通过率。
//!
//! 每条作答按卡**现在**所在牌组的顶层牌组归类（内核自己的牌组树，`sync2::config::DeckTree::root_of`；卡的牌组不在
//! 树里时按默认牌组，同 `DeckTree::effective`）；卡已不在缓存里的作答只进 `all`。取样窗口是 profile 的，各顶层牌组
//! 共用。
//!
//! # 估算
//!
//! 样本少时不能全信（第一天三次慢作答不该把估算翻倍），所以每个量都向一个先验收缩：先验算作 [PRIOR_WEIGHT] 条
//! 作答，样本越多先验越不起作用（Bayes 平均）。分两层（层级先验）：`all` 向固定先验 [FIXED_PRIOR] 收缩——每次作答
//! [PRIOR_ANSWER_MS]（AnkiDroid 的默认值），学习步通过率 [PRIOR_STEP_PASS]，复习通过率 [PRIOR_REVIEW_PASS]，每张
//! 新卡 / 每次复习答错走 1 次学习步；每个顶层牌组再向 `all` 的估计值收缩（同样算作 [PRIOR_WEIGHT] 条）。所以只答过
//! 几张的牌组接近整体水平，答得多的慢牌组（汉字）与快牌组（词汇）各自分开。
//!
//! - `t_new` / `t_step` / `t_review`：新卡、学习步（学习 + 重学）、复习（年轻 + 成熟）的平均用时；筛选复习不计。
//! - `steps_new`：每张新卡平均走几次学习步 = 学习作答数 ÷ 新卡作答数（实测，含答错重来；学习步多的牌组自然更大）。
//! - `steps_lapse`：每次复习答错平均走几次重学步 = 重学作答数 ÷ 复习答错数。
//! - `p_step` / `p_review`：学习步、复习的通过率（评分 > 1）。
//!
//! `new` = `t_new` + `steps_new` × `t_step`；`review` = `t_review` + (1 − `p_review`) × `steps_lapse` × `t_step`；
//! 已在学习中的卡还剩几步看不出来，按「这一步答对为止」：`learn` = `t_step` ÷ `p_step`。
//! `samples` = 取样的作答条数（0 = 全是先验）。

use std::collections::{BTreeMap, HashMap};

use serde_json::{Map, Value, json};

use crate::projection::DAY_MS;
use crate::store::stats::{K_LEARN, K_MATURE, K_NEW, K_RELEARN, K_YOUNG};

/// 取样看最近几个有作答的 SRS 日（含今天）。
pub(crate) const STUDY_DAYS: usize = 10;

/// 先验算作几条作答（[due_cost_json] 的收缩强度）。
const PRIOR_WEIGHT: f64 = 10.0;

/// 先验：每次作答的用时（毫秒，AnkiDroid 没有历史时的默认值）。
const PRIOR_ANSWER_MS: f64 = 20_000.0;

/// 先验：学习步的通过率。
const PRIOR_STEP_PASS: f64 = 0.85;

/// 先验：复习的通过率（常见的目标保留率）。
const PRIOR_REVIEW_PASS: f64 = 0.9;

/// 学习步通过率的下限：在一步上答对为止的期望次数是 1 / 通过率，率接近 0 时估算会炸开。
const MIN_STEP_PASS: f64 = 0.1;

/// 一类作答的累计。
#[derive(Debug, Default, Clone, Copy, PartialEq)]
pub(crate) struct Tally {
    /// 作答条数。
    pub n: i64,
    /// 答对（评分 > 1）条数。
    pub ok: i64,
    /// 带用时（> 0）的条数与它们的用时和。
    pub timed: i64,
    pub ms: i64,
}

impl Tally {
    fn add(&mut self, rating: i64, dur: i64) {
        self.n += 1;
        if rating > 1 {
            self.ok += 1;
        }
        if dur > 0 {
            self.timed += 1;
            self.ms += dur;
        }
    }

    fn plus(self, o: Tally) -> Tally {
        Tally {
            n: self.n + o.n,
            ok: self.ok + o.ok,
            timed: self.timed + o.timed,
            ms: self.ms + o.ms,
        }
    }

    /// 平均用时，向 [prior]（毫秒）收缩。
    fn avg_ms(self, prior: f64) -> f64 {
        (self.ms as f64 + PRIOR_WEIGHT * prior) / (self.timed as f64 + PRIOR_WEIGHT)
    }

    /// 通过率，向 [prior] 收缩。
    fn pass(self, prior: f64) -> f64 {
        (self.ok as f64 + PRIOR_WEIGHT * prior) / (self.n as f64 + PRIOR_WEIGHT)
    }
}

/// 一组作答（整个 profile 或一个顶层牌组）的取样：新卡、学习、重学、复习四类作答。
#[derive(Debug, Default, Clone, Copy, PartialEq)]
pub(crate) struct DueCostSample {
    pub new: Tally,
    pub learn: Tally,
    pub relearn: Tally,
    pub review: Tally,
}

impl DueCostSample {
    /// 并进一条作答；筛选复习与认不出的分类不计。
    pub(crate) fn add(&mut self, kind: i64, rating: i64, dur: i64) {
        let slot = match u8::try_from(kind) {
            Ok(K_NEW) => &mut self.new,
            Ok(K_LEARN) => &mut self.learn,
            Ok(K_RELEARN) => &mut self.relearn,
            Ok(K_YOUNG | K_MATURE) => &mut self.review,
            _ => return,
        };
        slot.add(rating, dur);
    }

    fn samples(&self) -> i64 {
        self.new.n + self.learn.n + self.relearn.n + self.review.n
    }
}

/// 取样结果：整个 profile 一份，每个（有作答的）顶层牌组一份。
#[derive(Debug, Default, Clone, PartialEq)]
pub(crate) struct DueCostSamples {
    pub all: DueCostSample,
    pub roots: BTreeMap<String, DueCostSample>,
}

/// 估算的各个量（文件头「估算」）：既是一层的结果，也是下一层的先验。
#[derive(Debug, Clone, Copy, PartialEq)]
struct Estimate {
    t_new: f64,
    t_step: f64,
    t_review: f64,
    p_step: f64,
    p_review: f64,
    steps_new: f64,
    steps_lapse: f64,
}

/// `all` 的先验（没有任何作答时的估算）。
const FIXED_PRIOR: Estimate = Estimate {
    t_new: PRIOR_ANSWER_MS,
    t_step: PRIOR_ANSWER_MS,
    t_review: PRIOR_ANSWER_MS,
    p_step: PRIOR_STEP_PASS,
    p_review: PRIOR_REVIEW_PASS,
    steps_new: 1.0,
    steps_lapse: 1.0,
};

impl Estimate {
    /// [s] 的每个量向 [prior] 的同一个量收缩。
    fn of(s: &DueCostSample, prior: &Estimate) -> Estimate {
        let steps = s.learn.plus(s.relearn);
        let lapses = (s.review.n - s.review.ok) as f64;
        Estimate {
            t_new: s.new.avg_ms(prior.t_new),
            t_step: steps.avg_ms(prior.t_step),
            t_review: s.review.avg_ms(prior.t_review),
            p_step: steps.pass(prior.p_step),
            p_review: s.review.pass(prior.p_review),
            // 每张新卡走几次学习步、每次复习答错走几次重学步：比值同样向先验收缩。
            steps_new: (s.learn.n as f64 + PRIOR_WEIGHT * prior.steps_new)
                / (s.new.n as f64 + PRIOR_WEIGHT),
            steps_lapse: (s.relearn.n as f64 + PRIOR_WEIGHT * prior.steps_lapse)
                / (lapses + PRIOR_WEIGHT),
        }
    }

    /// 每张待复习卡做完的期望用时 `{new, learn, review, samples}`。
    fn json(&self, samples: i64) -> Value {
        let p_step = self.p_step.max(MIN_STEP_PASS);
        let review = self.t_review + (1.0 - self.p_review) * self.steps_lapse * self.t_step;
        json!({
            "new": (self.t_new + self.steps_new * self.t_step).round() as i64,
            "learn": (self.t_step / p_step).round() as i64,
            "review": review.round() as i64,
            "samples": samples,
        })
    }
}

/// 两代读的取样 SQL 各自的表与列（作答表别名 `s`、卡缓存表别名 `k`）。
pub(crate) struct SampleSql<'a> {
    /// 作答表（有效评分作答的投影）。
    pub reviews: &'a str,
    /// 卡缓存表，与作答按主键左连（卡已不在缓存里时牌组为 NULL）。
    pub cards: &'a str,
    /// 连接条件。
    pub join: &'a str,
    /// 卡现在所在牌组的取值表达式（文本 ID）。
    pub deck: &'a str,
    /// 归属条件（`?1` = 集合 / profile）。
    pub owner: &'a str,
    /// 作答时刻列。
    pub at: &'a str,
}

/// 取样 SQL：有效评分作答 `(时刻, 分类, 评分, 用时, 卡现在的牌组)`，`to`（`?2`）之前、按时刻倒序（走 `(owner, 时刻)`
/// 索引倒着扫，[sample_rows] 凑够 [STUDY_DAYS] 个有作答的日子就停）。
pub(crate) fn sample_sql(q: &SampleSql<'_>) -> String {
    let SampleSql {
        reviews,
        cards,
        join,
        deck,
        owner,
        at,
    } = q;
    format!(
        "SELECT s.{at}, s.kind, s.rating, s.duration_ms, {deck} FROM {reviews} s \
         LEFT JOIN {cards} k ON {join} \
         WHERE {owner} AND s.rating IS NOT NULL AND s.{at} < ?2 ORDER BY s.{at} DESC"
    )
}

/// 请求 `{todayStart, to}`：今天（SRS 日）的起点与取样的截止时刻（不含）。
pub(crate) fn request(req: &Value) -> Result<(i64, i64), String> {
    let get = |k: &str| {
        req.get(k)
            .and_then(Value::as_i64)
            .ok_or_else(|| format!("due_cost: missing {k}"))
    };
    Ok((get("todayStart")?, get("to")?))
}

/// [sample_sql] 的一行：时刻、分类、评分、用时、卡现在的牌组（卡已不在缓存里为 None）。
pub(crate) type SampleRow = (i64, i64, i64, i64, Option<String>);

/// 把 [sample_sql] 的行（按时刻倒序）并成取样，凑够 [STUDY_DAYS] 个有作答的 SRS 日就停。SRS 日界是固定的 UTC 偏移 +
/// 翻日小时，一天恒为 [DAY_MS]：日序号 = (时刻 − 今天起点) 按 [DAY_MS] 向下取整。[root] 把牌组 ID 换成它的顶层牌组
/// （每个牌组只问一次）。
pub(crate) fn sample_rows<I>(
    today_start: i64,
    rows: I,
    mut root: impl FnMut(&str) -> String,
) -> Result<DueCostSamples, String>
where
    I: IntoIterator<Item = Result<SampleRow, String>>,
{
    let mut out = DueCostSamples::default();
    let mut roots: HashMap<String, String> = HashMap::new();
    let mut days = 0usize;
    let mut last_day: Option<i64> = None;
    for row in rows {
        let (at, kind, rating, dur, deck) = row?;
        let day = (at - today_start).div_euclid(DAY_MS);
        if last_day != Some(day) {
            if days == STUDY_DAYS {
                break;
            }
            days += 1;
            last_day = Some(day);
        }
        out.all.add(kind, rating, dur);
        if let Some(deck) = deck {
            let r = roots.entry(deck).or_insert_with_key(|d| root(d)).clone();
            out.roots.entry(r).or_default().add(kind, rating, dur);
        }
    }
    Ok(out)
}

/// 每张待复习卡做完的期望用时（模块文件头「估算」）：`{all: {...}, roots: {顶层牌组: {...}}}`。
pub(crate) fn due_cost_json(s: &DueCostSamples) -> Value {
    let all = Estimate::of(&s.all, &FIXED_PRIOR);
    let roots: Map<String, Value> = s
        .roots
        .iter()
        .filter(|(_, r)| r.samples() > 0)
        .map(|(id, r)| (id.clone(), Estimate::of(r, &all).json(r.samples())))
        .collect();
    json!({"all": all.json(s.all.samples()), "roots": roots})
}

#[cfg(test)]
mod tests {
    use super::*;

    const T: i64 = 1_800_000_000_000;

    /// 都在牌组 `D` 里的作答行。
    fn rows(v: &[(i64, u8, i64, i64)]) -> Vec<Result<SampleRow, String>> {
        v.iter()
            .map(|&(at, k, r, d)| Ok((at, k as i64, r, d, Some("D".to_owned()))))
            .collect()
    }

    /// 只有整个 profile 一份取样时的估算（`all`）。
    fn due_cost_json_of(s: &DueCostSample) -> Value {
        due_cost_json(&DueCostSamples {
            all: *s,
            roots: BTreeMap::new(),
        })["all"]
            .clone()
    }

    /// 没有作答：全是先验（新卡 20 s + 1 次学习步 20 s；在学的卡 20 s ÷ 0.85；复习 20 s + 10% × 1 × 20 s）。
    #[test]
    fn no_history_is_the_prior() {
        let c = due_cost_json_of(&DueCostSample::default());
        assert_eq!(c["new"], 40_000);
        assert_eq!(c["learn"], 23_529);
        assert_eq!(c["review"], 22_000);
        assert_eq!(c["samples"], 0);
    }

    /// 样本少时向先验收缩：第一天三次 60 秒的新卡作答只把平均拉到 (180 + 200) / 13 ≈ 29 秒，不是 60 秒。
    #[test]
    fn few_answers_shrink_toward_the_prior() {
        let mut s = DueCostSample::default();
        for _ in 0..3 {
            s.add(K_NEW as i64, 3, 60_000);
        }
        let new = due_cost_json_of(&s)["new"].as_i64().unwrap();
        // 380 000 / 13 ≈ 29 230.8 ms 的新卡 + 学习步 (0 + 10) / (3 + 10) 次 × 20 s ≈ 15 384.6 ms。
        assert_eq!(new, 44_615);
        // 样本多了就以实测为准。
        let mut s = DueCostSample::default();
        for _ in 0..1_000 {
            s.add(K_NEW as i64, 3, 60_000);
            s.add(K_LEARN as i64, 3, 5_000);
        }
        let c = due_cost_json_of(&s);
        let new = c["new"].as_i64().unwrap();
        assert!((new - 65_000).abs() < 700, "{new}");
    }

    /// 学习步数是实测的：每张新卡走 3 次学习步的牌组，新卡用时就含 3 次学习步。
    #[test]
    fn learning_steps_per_new_card_are_measured() {
        let mut s = DueCostSample::default();
        for _ in 0..500 {
            s.add(K_NEW as i64, 3, 10_000);
            for _ in 0..3 {
                s.add(K_LEARN as i64, 3, 5_000);
            }
        }
        let new = due_cost_json_of(&s)["new"].as_i64().unwrap();
        // ≈ 10 s + 3 × 5 s。
        assert!((new - 25_000).abs() < 600, "{new}");
    }

    /// 复习答错按实测的重学步数与复习错误率加上去；用时为 0 的作答只算次数、不进平均用时；筛选复习不计。
    #[test]
    fn lapses_relearning_and_untimed_answers() {
        let mut s = DueCostSample::default();
        for i in 0..1_000 {
            // 复习：8 s，错误率 20%。
            s.add(K_YOUNG as i64, if i % 5 == 0 { 1 } else { 3 }, 8_000);
            // 不带用时的导入复习：不改平均用时。
            s.add(K_MATURE as i64, 3, 0);
        }
        for _ in 0..400 {
            // 每次答错走 2 次重学步，6 s 一次，全对。
            s.add(K_RELEARN as i64, 3, 6_000);
        }
        s.add(5, 1, 50_000);
        let c = due_cost_json_of(&s);
        assert_eq!(s.review.n, 2_000);
        assert_eq!(s.review.timed, 1_000);
        // 复习 ≈ 8 s + 10% 错误率（2000 条里 200 错）× 2 步 × 6 s。
        let review = c["review"].as_i64().unwrap();
        assert!((review - 9_200).abs() < 200, "{review}");
        assert_eq!(c["samples"], 2_400);
    }

    /// 取样按有作答的 SRS 日数：停了一个月再回来，仍取最近 10 个学过的日子，不退回先验。
    #[test]
    fn samples_the_last_ten_study_days() {
        let mut v = Vec::new();
        // 今天一条、40 天前起每天一条（共 12 天），按时刻倒序给。
        v.push((T + 1_000, K_NEW, 3, 9_000));
        for d in 40..52 {
            v.push((T - d * DAY_MS + 1_000, K_NEW, 3, 9_000));
        }
        let s = sample_rows(T, rows(&v), |d| d.to_owned()).unwrap().all;
        assert_eq!(s.new.n, 10, "today + the 9 most recent study days");
        // 同一天的几条只算一天。
        let same_day = rows(&[
            (T + 3, K_NEW, 3, 1),
            (T + 2, K_NEW, 3, 1),
            (T - 1, K_NEW, 3, 1),
        ]);
        let s = sample_rows(T, same_day, |d| d.to_owned()).unwrap().all;
        assert_eq!(s.new.n, 3);
    }

    /// 顶层牌组 = 牌组 ID 里 `::` 之前那段（测试用的树）。
    fn root_of(d: &str) -> String {
        d.split("::").next().unwrap_or(d).to_owned()
    }

    fn review_ms(c: &Value) -> i64 {
        c["review"].as_i64().unwrap()
    }

    /// 每个顶层牌组一份：慢的汉字牌组（含子牌组的作答）与快的词汇牌组分开，整体在两者之间；卡已不在缓存里的作答
    /// 只进整体。
    #[test]
    fn each_root_deck_has_its_own_cost() {
        let mut v: Vec<Result<SampleRow, String>> = Vec::new();
        for i in 0..500 {
            let at = T + 10_000 - i;
            v.push(Ok((
                at,
                K_YOUNG as i64,
                3,
                40_000,
                Some("Kanji::N1".to_owned()),
            )));
            v.push(Ok((
                at,
                K_YOUNG as i64,
                3,
                40_000,
                Some("Kanji".to_owned()),
            )));
            v.push(Ok((at, K_YOUNG as i64, 3, 5_000, Some("Vocab".to_owned()))));
        }
        v.push(Ok((T, K_YOUNG as i64, 3, 60_000, None)));
        let mut asked = Vec::new();
        let s = sample_rows(T, v, |d| {
            asked.push(d.to_owned());
            root_of(d)
        })
        .unwrap();
        asked.sort();
        assert_eq!(
            asked,
            ["Kanji", "Kanji::N1", "Vocab"],
            "one lookup per deck"
        );
        assert_eq!(s.all.review.n, 1_501);
        assert_eq!(s.roots["Kanji"].review.n, 1_000);
        assert_eq!(s.roots["Vocab"].review.n, 500);

        let c = due_cost_json(&s);
        let (all, kanji, vocab) = (
            review_ms(&c["all"]),
            review_ms(&c["roots"]["Kanji"]),
            review_ms(&c["roots"]["Vocab"]),
        );
        assert!((kanji - 40_000).abs() < 300, "{kanji}");
        assert!((vocab - 5_000).abs() < 600, "{vocab}");
        assert!(vocab < all && all < kanji, "{vocab} < {all} < {kanji}");
        assert_eq!(c["roots"]["Kanji"]["samples"], 1_000);
        assert_eq!(c["all"]["samples"], 1_501);
        assert_eq!(c["roots"].as_object().unwrap().len(), 2);
    }

    /// 层级先验：只答过一张的顶层牌组向整体的估计收缩（整体都是 5 秒的快作答时它也接近 5 秒），不向固定先验的
    /// 20 秒收缩；整体本身仍向固定先验收缩。
    #[test]
    fn a_root_with_few_answers_shrinks_toward_the_profile() {
        let mut v: Vec<Result<SampleRow, String>> = Vec::new();
        for i in 0..1_000 {
            v.push(Ok((
                T + 10_000 - i,
                K_YOUNG as i64,
                3,
                5_000,
                Some("Vocab".to_owned()),
            )));
        }
        v.push(Ok((T, K_YOUNG as i64, 3, 5_000, Some("Fresh".to_owned()))));
        let c = due_cost_json(&sample_rows(T, v, root_of).unwrap());
        let (all, fresh) = (review_ms(&c["all"]), review_ms(&c["roots"]["Fresh"]));
        assert!((fresh - all).abs() < 300, "{fresh} vs {all}");
        // 向固定先验收缩的话：(5 s + 10 × 20 s) / 11 ≈ 18.6 s。
        assert!(fresh < 6_000, "{fresh}");
        // 没有作答：整体就是固定先验，也没有任何顶层牌组。
        let none = due_cost_json(&DueCostSamples::default());
        assert_eq!(none["all"], due_cost_json_of(&DueCostSample::default()));
        assert_eq!(none["roots"], json!({}));
    }

    #[test]
    fn request_needs_both_fields() {
        assert_eq!(
            request(&json!({"todayStart": T, "to": T + 5})).unwrap(),
            (T, T + 5)
        );
        assert!(request(&json!({"to": T})).is_err());
    }
}
