//! 歌曲衔接「智能衔接」的选点：两首的分析结果进、一个衔接方案出。纯函数；所有规则、打分、降级原因都在这里，
//! Dart 侧只执行（docs/specs/2027-01-01-music-smart-transition-design.md）。
//!
//! 从上往下，满足就用：
//! - **A 对拍**：两边拍子都稳、速度几乎相同（重叠期累计偏差 ≤ [MAX_DRIFT_MS]），首拍对首拍叠几小节；
//! - **B 小节**：从前一首段落边界 / 结尾处的小节首拍离开，后一首的首个强拍落在同一刻；
//! - **C 自带淡出**：前一首自己已经淡到主体以下约 12 dB 时让后一首进来，不再额外淡出它；
//! - **D 裁静音**：去掉首尾静音再做普通交叉淡入；
//! - **E 普通交叉淡入**：没有有把握的点（[FfcManaMixPlan::reason] 写明原因），时间参数由调用方按设置算。
//!
//! 硬约束（[within_limits] 最后统一核一遍）：离开点不早于最后一段人声结束（A / B 两级）、非静音部分最多裁
//! [MAX_TAIL_TRIM_MS]、至少放完全曲 60%；后一首最多跳过 [MAX_INTRO_SKIP_MS] 非静音内容、不跳过人声。不变速。

use super::format::{Analysis, FLAG_STEMS_PARTIAL};
use super::mix_profile::{LocalGrid, Profile};

/// 方案的级别。
pub const TIER_BEATMATCHED: u32 = 1;
pub const TIER_BAR: u32 = 2;
pub const TIER_OWN_FADE: u32 = 3;
pub const TIER_TRIM: u32 = 4;
pub const TIER_PLAIN: u32 = 5;

/// 退回普通交叉淡入的原因（`tier` 为 [TIER_PLAIN] 时）。
pub const REASON_NONE: u32 = 0;
/// 分析结果不全（旧布局没有响度 / 人声分离还在跑 / 整首静音）。
pub const REASON_INCOMPLETE: u32 = 1;
/// 短于 60 秒。
pub const REASON_TOO_SHORT: u32 = 2;
/// 分析没有覆盖到歌尾（超过 20 分钟）。
pub const REASON_TOO_LONG: u32 = 3;
/// 分析的时长与播放器报的对不上，时间轴不可信。
pub const REASON_DURATION_MISMATCH: u32 = 4;
/// 没有有把握的衔接点。
pub const REASON_NO_POINT: u32 = 5;

/// 一个衔接方案。时间都是媒体时间（毫秒），相对各自曲目的开头。
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct FfcManaMixPlan {
    /// `TIER_*`。
    pub tier: u32,
    /// `REASON_*`。
    pub reason: u32,
    /// 前一首放到这里时后一首开始出声；也是前一首淡出的起点。
    pub exit_ms: u32,
    /// 后一首从这里开始放。
    pub entry_ms: u32,
    /// 两首一起响多久；之后前一首不再出声。
    pub overlap_ms: u32,
    /// 后一首的淡入长度（≤ 重叠长度）。
    pub fade_in_ms: u32,
    /// 1 = 前一首自己已经在淡出，不再给它加淡出。
    pub keep_tail: u32,
}

const MIN_DURATION_MS: f64 = 60_000.0;
const MAX_DURATION_MS: f64 = (super::pcm::MAX_SECONDS * 1000) as f64;
const MAX_DURATION_MISMATCH_MS: f64 = 100.0;

/// 前一首最多裁掉这么多非静音内容；至少放完这么多比例。
const MAX_TAIL_TRIM_MS: f64 = 20_000.0;
const MIN_PLAYED: f64 = 0.6;
/// 后一首最多跳过这么多非静音内容。
const MAX_INTRO_SKIP_MS: f64 = 10_000.0;
/// 离文件尾留的余量：时长估计差一两帧时，曲尾不会以非零增益被截断。
const END_GUARD_MS: f64 = 50.0;

/// 对拍：重叠期累计偏差上限、重叠长度上限。
const MAX_DRIFT_MS: f64 = 25.0;
const MAX_OVERLAP_MS: f64 = 12_000.0;
/// 段落边界：前后差异至少这么大。
const MIN_NOVELTY: f64 = 0.25;
/// 每裁掉一秒扣的分（差异 0.4 抵得上多放 20 秒）。
const TRIM_COST_PER_MS: f64 = 0.02 / 1000.0;
/// 没有明显段落时，离结尾这么近的小节首拍也行。
const NEAR_END_MS: f64 = 6_000.0;
/// 落拍前留给后一首起振的一点提前量。
const ATTACK_LEAD_MS: f64 = 50.0;
/// 跳前奏：之后至少响这么多（dB）、差异至少这么大。
const INTRO_RISE_DB: f64 = 6.0;
const INTRO_NOVELTY: f64 = 0.3;
/// 首尾静音短于这么多不值得裁。
const MIN_SILENCE_MS: f64 = 200.0;
const MIN_OVERLAP_MS: f64 = 400.0;

fn plain(reason: u32) -> FfcManaMixPlan {
    FfcManaMixPlan {
        tier: TIER_PLAIN,
        reason,
        ..Default::default()
    }
}

/// 后一首从哪里进来。
struct Entry {
    /// 开始放的位置。
    at: f64,
    /// 从 [Self::at] 到要对齐的那个强拍有多远（没有稳定拍子为 0）。
    lead: f64,
    grid: Option<LocalGrid>,
}

/// 选点。[from_duration_ms] = 播放器报的前一首时长（0 = 不核对）；[fallback_ms] = 设置里的交叉淡入长度。
pub(crate) fn plan(
    from: &Analysis,
    to: &Analysis,
    from_duration_ms: u32,
    fallback_ms: u32,
) -> FfcManaMixPlan {
    if (from.flags | to.flags) & FLAG_STEMS_PARTIAL != 0 {
        return plain(REASON_INCOMPLETE);
    }
    let (Some(a), Some(b)) = (Profile::new(from), Profile::new(to)) else {
        return plain(REASON_INCOMPLETE);
    };
    if a.duration < MIN_DURATION_MS || b.duration < MIN_DURATION_MS {
        return plain(REASON_TOO_SHORT);
    }
    if a.duration >= MAX_DURATION_MS {
        return plain(REASON_TOO_LONG);
    }
    let reported = f64::from(from_duration_ms);
    if reported > 0.0 && (reported - a.duration).abs() > MAX_DURATION_MISMATCH_MS {
        return plain(REASON_DURATION_MISMATCH);
    }
    let entry = pick_entry(&b);
    beatmatched(&a, &b, &entry)
        .or_else(|| bar(&a, &entry))
        .or_else(|| own_fade(&a, &entry))
        .or_else(|| trim(&a, &b, f64::from(fallback_ms)))
        .filter(|p| within_limits(p, &a, &b))
        .unwrap_or_else(|| plain(REASON_NO_POINT))
}

fn make(
    tier: u32,
    exit: f64,
    entry: f64,
    overlap: f64,
    fade_in: f64,
    keep_tail: bool,
) -> FfcManaMixPlan {
    let ms = |v: f64| v.max(0.0).round() as u32;
    FfcManaMixPlan {
        tier,
        reason: REASON_NONE,
        exit_ms: ms(exit),
        entry_ms: ms(entry),
        overlap_ms: ms(overlap),
        fade_in_ms: ms(fade_in.min(overlap)),
        keep_tail: keep_tail.into(),
    }
}

/// 最早能离开前一首的时刻：人声都唱完了、裁得不过分、放得够多。
fn earliest_exit(a: &Profile) -> f64 {
    a.last_voice
        .unwrap_or(0.0)
        .max(a.sound_end - MAX_TAIL_TRIM_MS)
        .max(a.duration * MIN_PLAYED)
}

/// 前一首在 [at] 之前还有没有东西可裁、裁得值不值：段落差异越大、越靠后越好。
fn exit_score(a: &Profile, at: f64) -> (f64, f64) {
    let novelty = a.novelty(at);
    (
        novelty,
        novelty.min(0.8) - (a.sound_end - at) * TRIM_COST_PER_MS,
    )
}

fn pick_entry(b: &Profile) -> Entry {
    let start = b.sound_start;
    let none = Entry {
        at: start,
        lead: 0.0,
        grid: None,
    };
    let Some(grid) = b.grid(start - 100.0, start + 20_000.0) else {
        return none;
    };
    let bar = grid.period * f64::from(b.beats_per_bar().max(1));
    let voice = b.first_voice.unwrap_or(f64::INFINITY);
    let downs = b.downbeats(start - 100.0, start + MAX_INTRO_SKIP_MS);
    let Some(first) = downs
        .first()
        .map(|d| grid.snap(*d))
        .filter(|d| d - start <= bar + 100.0)
    else {
        return none;
    };
    // 前奏明显比后面轻、之后才真正开始：直接落到那里。
    let skip = downs
        .iter()
        .map(|d| (grid.snap(*d), b.novelty(*d), b.loudness_change(*d)))
        .filter(|(d, n, rise)| {
            *d > first
                && *d - ATTACK_LEAD_MS <= voice
                && *d - start <= MAX_INTRO_SKIP_MS
                && *n >= INTRO_NOVELTY
                && *rise >= INTRO_RISE_DB
        })
        .max_by(|x, y| x.1.total_cmp(&y.1))
        .map(|v| v.0);
    let target = skip.unwrap_or(first).max(0.0);
    // 第一拍之前的弱起也要放出来：首拍前有声音时从出声处进，不从首拍切。
    let lead = if skip.is_none() && target - start > ATTACK_LEAD_MS {
        target - start
    } else {
        target.min(ATTACK_LEAD_MS)
    };
    Entry {
        at: target - lead,
        lead,
        grid: Some(grid),
    }
}

/// A：首拍对首拍叠几小节。
fn beatmatched(a: &Profile, b: &Profile, entry: &Entry) -> Option<FfcManaMixPlan> {
    let bars = a.beats_per_bar();
    let coming = entry.grid.as_ref()?;
    if bars == 0 || bars != b.beats_per_bar() {
        return None;
    }
    let earliest = earliest_exit(a) + entry.lead;
    let latest = a.fade_from.unwrap_or(a.sound_end);
    for count in [8u32, 4, 2] {
        let beats = f64::from(count * bars);
        let best = a
            .downbeats(earliest, latest)
            .into_iter()
            .filter_map(|d| {
                let leaving = a.grid(d - 8_000.0, latest.min(d + 16_000.0))?;
                let overlap = beats * leaving.period;
                let at = leaving.snap(d);
                // 速度可以是对方的一半 / 两倍。
                let drift = [0.5, 1.0, 2.0]
                    .iter()
                    .map(|r| (leaving.period - r * coming.period).abs() * beats)
                    .fold(f64::INFINITY, f64::min);
                (overlap + entry.lead <= MAX_OVERLAP_MS
                    && at + overlap <= latest
                    && at - entry.lead >= earliest_exit(a)
                    && drift <= MAX_DRIFT_MS)
                    .then(|| (exit_score(a, at).1, at, overlap))
            })
            .max_by(|x, y| x.0.total_cmp(&y.0));
        if let Some((_, at, overlap)) = best {
            let whole = overlap + entry.lead;
            return Some(make(
                TIER_BEATMATCHED,
                at - entry.lead,
                entry.at,
                whole,
                whole,
                false,
            ));
        }
    }
    None
}

/// B：从小节首拍离开，后一首的强拍落在同一刻。
fn bar(a: &Profile, entry: &Entry) -> Option<FfcManaMixPlan> {
    let latest = a.fade_from.unwrap_or(a.sound_end);
    let candidates = a.downbeats(earliest_exit(a) + entry.lead, latest);
    let scored: Vec<(f64, f64, f64)> = candidates
        .iter()
        .map(|d| {
            let (novelty, score) = exit_score(a, *d);
            (*d, novelty, score)
        })
        .collect();
    let (at, leaving, _) = scored
        .iter()
        .filter(|(d, novelty, _)| {
            // 自带淡出的歌只认真正的段落边界；别在它已经开始变轻的地方再切一刀。
            *novelty >= MIN_NOVELTY || (a.fade_from.is_none() && a.sound_end - d <= NEAR_END_MS)
        })
        .filter_map(|(d, _, score)| {
            let grid = a.grid(d - 16_000.0, d + 1_000.0)?;
            let at = grid.snap(*d);
            (at - entry.lead >= earliest_exit(a)).then_some((at, grid, *score))
        })
        .max_by(|x, y| x.2.total_cmp(&y.2))?;
    let exit = at - entry.lead;
    let both_heavy = leaving.heavy && entry.grid.as_ref().is_some_and(|g| g.heavy);
    let bar_ms = leaving.period * f64::from(a.beats_per_bar().max(1));
    let wanted = entry.lead
        + if both_heavy {
            2.0 * leaving.period
        } else {
            (2.0 * bar_ms).clamp(4_000.0, 8_000.0)
        };
    let overlap = wanted.min(a.duration - END_GUARD_MS - exit);
    if overlap < entry.lead + MIN_OVERLAP_MS {
        return None;
    }
    // 两边鼓都重：后一首从强拍原样起，不把第一下鼓淡掉。
    let fade_in = if both_heavy { entry.lead } else { overlap };
    Some(make(TIER_BAR, exit, entry.at, overlap, fade_in, false))
}

/// C：前一首自己淡出，后一首在它变轻时进来。
fn own_fade(a: &Profile, entry: &Entry) -> Option<FfcManaMixPlan> {
    let end = a.sound_end.min(a.duration - END_GUARD_MS);
    let exit = a.fade_from?.max(end - MAX_OVERLAP_MS);
    let overlap = end - exit;
    let heavy = entry.grid.as_ref().is_some_and(|g| g.heavy);
    let fade_in = if heavy { entry.lead } else { 2_000.0 };
    Some(make(TIER_OWN_FADE, exit, entry.at, overlap, fade_in, true))
}

/// D：去掉首尾静音后照常交叉淡入。
fn trim(a: &Profile, b: &Profile, fallback: f64) -> Option<FfcManaMixPlan> {
    if a.duration - a.sound_end < MIN_SILENCE_MS && b.sound_start < MIN_SILENCE_MS {
        return None;
    }
    let end = a.sound_end.min(a.duration - END_GUARD_MS);
    let mut overlap = fallback.min(MAX_OVERLAP_MS);
    // 两边都在唱的话少叠一点。
    let singing_out = a.last_voice.is_some_and(|v| v > end - overlap);
    let singing_in = b.first_voice.is_some_and(|v| v < b.sound_start + overlap);
    if singing_out && singing_in {
        overlap = (end - a.last_voice.unwrap_or(end))
            .max(1_000.0)
            .min(overlap);
    }
    Some(make(
        TIER_TRIM,
        end - overlap,
        b.sound_start,
        overlap,
        overlap,
        false,
    ))
}

/// 硬约束：任何一级的方案都得过；过不了就当没有合适的点。
fn within_limits(p: &FfcManaMixPlan, a: &Profile, b: &Profile) -> bool {
    let (exit, entry, overlap) = (
        f64::from(p.exit_ms),
        f64::from(p.entry_ms),
        f64::from(p.overlap_ms),
    );
    let whole_voice = p.tier > TIER_BAR || a.last_voice.is_none_or(|v| exit + 1.0 >= v);
    exit + 1.0 >= a.duration * MIN_PLAYED
        && exit + overlap <= a.duration
        && a.sound_end - (exit + overlap) <= MAX_TAIL_TRIM_MS
        && whole_voice
        && (200.0..=MAX_OVERLAP_MS + 1.0).contains(&overlap)
        && p.fade_in_ms <= p.overlap_ms
        && entry - b.sound_start <= MAX_INTRO_SKIP_MS
        && b.first_voice.is_none_or(|v| entry <= v + 1.0)
        && entry + overlap <= 0.45 * b.duration
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::music_analysis::format::FLAG_VOCAL_MODEL;

    const FPS: f64 = 22050.0 / 256.0;

    /// 一首「画出来的」歌：给定速度、段落、人声、静音，直接填 [Analysis]。
    struct Song {
        secs: f64,
        bpm: f64,
        meter: u32,
        first_beat: f64,
        drums: bool,
        /// 拍点抖动（毫秒；确定性伪随机）。
        jitter: f64,
        beats: bool,
        /// 每秒的响度（dBFS）。
        loud: Box<dyn Fn(f64) -> f32>,
        voice: Vec<(f64, f64)>,
        /// 从这一秒起换了段落（频段能量变了）。
        sections: Vec<f64>,
    }

    impl Default for Song {
        fn default() -> Self {
            Self {
                secs: 180.0,
                bpm: 120.0,
                meter: 4,
                first_beat: 0.0,
                drums: true,
                jitter: 0.0,
                beats: true,
                loud: Box::new(|_| -12.0),
                voice: vec![(20.0, 160.0)],
                sections: vec![],
            }
        }
    }

    impl Song {
        fn build(&self) -> Analysis {
            let n = (self.secs * FPS) as usize;
            let period = 60.0 / self.bpm;
            let beats: Vec<f64> = (0..)
                .map(|i| self.first_beat + f64::from(i) * period)
                .take_while(|t| *t < self.secs)
                .collect();
            let noisy = |i: usize, t: &f64| {
                let r = f64::from((i as u32).wrapping_mul(2_654_435_761) >> 16) / 65536.0 - 0.5;
                (t * 1000.0 + r * 2.0 * self.jitter).round() as i32
            };
            let beats_ms: Vec<i32> = beats.iter().enumerate().map(|(i, t)| noisy(i, t)).collect();
            let mut onset = vec![0.05f32; n];
            if self.beats {
                for t in &beats {
                    let at = (t * FPS).round() as usize;
                    if at < n {
                        onset[at] = 0.9;
                    }
                }
            }
            let band: Vec<f32> = (0..n)
                .map(|i| {
                    let t = i as f64 / FPS;
                    let k = self.sections.iter().filter(|s| **s <= t).count();
                    if k % 2 == 0 { 0.6 } else { 0.25 }
                })
                .collect();
            let voiced = |t: f64| self.voice.iter().any(|(s, e)| (*s..*e).contains(&t));
            let downbeats: Vec<i32> = beats_ms
                .iter()
                .copied()
                .step_by(self.meter as usize)
                .collect();
            Analysis {
                flags: FLAG_VOCAL_MODEL,
                frame_rate: FPS as f32,
                power: band.clone(),
                low: band.clone(),
                mid: band.clone(),
                low_mid: band.clone(),
                upper_mid: band.clone(),
                high: band,
                onset,
                vocal: (0..n)
                    .map(|i| if voiced(i as f64 / FPS) { 0.9 } else { 0.0 })
                    .collect(),
                beats_per_bar: self.meter,
                downbeats_ms: if self.beats { downbeats } else { vec![] },
                hits_ms: if self.drums { beats_ms.clone() } else { vec![] },
                hit_strength: if self.drums {
                    vec![0.8; beats_ms.len()]
                } else {
                    vec![]
                },
                hit_kind: if self.drums {
                    vec![0; beats_ms.len()]
                } else {
                    vec![]
                },
                beats_ms: if self.beats { beats_ms } else { vec![] },
                duration_ms: (self.secs * 1000.0) as u32,
                loudness_db: (0..(self.secs * 10.0) as usize)
                    .map(|i| (self.loud)(i as f64 / 10.0))
                    .collect(),
                ..Default::default()
            }
        }
    }

    fn run(a: &Song, b: &Song) -> FfcManaMixPlan {
        plan(&a.build(), &b.build(), 0, 4000)
    }

    #[test]
    fn same_tempo_songs_overlap_bar_on_bar() {
        // 人声 160 s 结束，165 s 起换段落；两首都是 120 BPM。
        let p = run(
            &Song {
                sections: vec![164.0],
                ..Default::default()
            },
            &Song::default(),
        );
        assert_eq!(p.tier, TIER_BEATMATCHED, "{p:?}");
        assert_eq!(p.overlap_ms, 8_000, "{p:?}");
        // 小节 2 秒一个：后一首的首拍落在前一首的首拍上。
        assert!((p.exit_ms - p.entry_ms).is_multiple_of(2000), "{p:?}");
        assert!(p.exit_ms >= 160_000);
        // 一半速度也能对上；差 2% 就不行了。
        let half = run(
            &Song::default(),
            &Song {
                bpm: 60.0,
                ..Default::default()
            },
        );
        assert_eq!(half.tier, TIER_BEATMATCHED, "{half:?}");
        let off = run(
            &Song::default(),
            &Song {
                bpm: 122.5,
                ..Default::default()
            },
        );
        assert_eq!(off.tier, TIER_BAR, "{off:?}");
    }

    #[test]
    fn leaves_on_the_section_boundary_after_the_vocals() {
        // 90 BPM、每小节 8/3 秒；170.667 s 是小节首拍也是段落边界。
        let a = Song {
            bpm: 90.0,
            sections: vec![64.0 * 8.0 / 3.0],
            ..Default::default()
        };
        let p = run(
            &a,
            &Song {
                bpm: 128.0,
                ..Default::default()
            },
        );
        assert_eq!(p.tier, TIER_BAR, "{p:?}");
        assert!((i64::from(p.exit_ms) - 170_667).abs() <= 2, "{p:?}");
        assert_eq!(p.entry_ms, 0);
        // 两边鼓都重：只叠两拍，后一首第一下鼓不淡入。
        assert_eq!(p.overlap_ms, 1333);
        assert_eq!(p.fade_in_ms, 0);
        // 后一首鼓弱：叠长一点、正常淡入。
        let soft = run(
            &a,
            &Song {
                bpm: 128.0,
                drums: false,
                ..Default::default()
            },
        );
        assert_eq!(soft.tier, TIER_BAR);
        assert!((4_000..=8_000).contains(&soft.overlap_ms), "{soft:?}");
        assert_eq!(soft.fade_in_ms, soft.overlap_ms);
    }

    #[test]
    fn three_four_time_lands_on_bars() {
        let a = Song {
            bpm: 100.0,
            meter: 3,
            ..Default::default()
        };
        let p = run(
            &a,
            &Song {
                bpm: 128.0,
                ..Default::default()
            },
        );
        assert_eq!(p.tier, TIER_BAR, "{p:?}");
        let off = p.exit_ms % 1800;
        assert!(off.min(1800 - off) <= 2, "{p:?}");
    }

    #[test]
    fn tempo_fit_beats_the_quantised_median() {
        // 拍点量化到 11.6 ms 一帧：128 BPM 的拍间隔中位数会差约 1%，直线拟合要在 0.1% 内。
        let song = Song {
            bpm: 128.0,
            ..Default::default()
        };
        let mut a = song.build();
        for t in &mut a.beats_ms {
            *t = ((f64::from(*t) / 1000.0 * FPS).round() / FPS * 1000.0).round() as i32;
        }
        let p = Profile::new(&a).unwrap();
        let g = p.grid(150_000.0, 170_000.0).unwrap();
        let bpm = 60_000.0 / g.period;
        assert!((bpm / 128.0 - 1.0).abs() < 0.001, "{bpm}");
    }

    #[test]
    fn a_tempo_change_mid_song_uses_the_tail_tempo() {
        let fast = Song {
            secs: 90.0,
            bpm: 120.0,
            voice: vec![(10.0, 60.0)],
            ..Default::default()
        };
        let mut a = fast.build();
        // 前 45 秒 100 BPM、之后 120 BPM。
        a.beats_ms = (0..75)
            .map(|i| i * 600)
            .chain((0..90).map(|i| 45_000 + i * 500))
            .collect();
        a.downbeats_ms = a.beats_ms[75..].iter().copied().step_by(4).collect();
        let p = plan(&a, &Song::default().build(), 0, 4000);
        assert_eq!(p.tier, TIER_BEATMATCHED, "{p:?}");
        assert_eq!((p.exit_ms - 45_000) % 2000, 0, "{p:?}");
    }

    #[test]
    fn a_fading_song_is_not_faded_twice() {
        // 一路唱到底、最后 12 秒自己淡出。
        let a = Song {
            voice: vec![(20.0, 180.0)],
            loud: Box::new(|t| {
                if t < 168.0 {
                    -12.0
                } else {
                    -12.0 - 4.0 * (t - 168.0) as f32
                }
            }),
            ..Default::default()
        };
        let p = run(
            &a,
            &Song {
                bpm: 97.0,
                ..Default::default()
            },
        );
        assert_eq!(p.tier, TIER_OWN_FADE, "{p:?}");
        assert_eq!(p.keep_tail, 1);
        assert!((170_000..=172_500).contains(&p.exit_ms), "{p:?}");
        assert!(p.exit_ms + p.overlap_ms >= 178_000, "{p:?}");
    }

    #[test]
    fn silence_is_trimmed_before_a_plain_crossfade() {
        let a = Song {
            beats: false,
            drums: false,
            voice: vec![(20.0, 172.0)],
            loud: Box::new(|t| if t < 172.0 { -12.0 } else { -90.0 }),
            ..Default::default()
        };
        let b = Song {
            beats: false,
            drums: false,
            voice: vec![(3.0, 150.0)],
            loud: Box::new(|t| if t < 3.0 { -90.0 } else { -12.0 }),
            ..Default::default()
        };
        let p = run(&a, &b);
        assert_eq!(p.tier, TIER_TRIM, "{p:?}");
        assert_eq!(p.exit_ms + p.overlap_ms, 172_000);
        assert_eq!(p.entry_ms, 3_000);
        // 两边都在唱：只叠一秒。
        assert_eq!(p.overlap_ms, 1_000);
    }

    #[test]
    fn a_quiet_intro_is_skipped_but_never_past_the_vocals() {
        let b = |voice: f64| Song {
            bpm: 128.0,
            voice: vec![(voice, 150.0)],
            // 第 5 小节（7.5 s）起乐队进来。
            loud: Box::new(|t| if t < 7.5 { -30.0 } else { -12.0 }),
            sections: vec![7.5],
            ..Default::default()
        };
        let a = Song {
            bpm: 90.0,
            ..Default::default()
        };
        let skipped = run(&a, &b(20.0));
        assert_eq!(skipped.entry_ms, 7_450, "{skipped:?}");
        let sung = run(&a, &b(3.0));
        assert_eq!(sung.entry_ms, 0, "{sung:?}");
    }

    #[test]
    fn a_pickup_before_the_first_downbeat_is_kept() {
        // 首拍在 1.2 s，之前有弱起。
        let b = Song {
            bpm: 128.0,
            first_beat: 1.2,
            ..Default::default()
        };
        let p = run(
            &Song {
                bpm: 90.0,
                ..Default::default()
            },
            &b,
        );
        assert_eq!(p.tier, TIER_BAR, "{p:?}");
        assert_eq!(p.entry_ms, 0);
        // 前一首的小节首拍 = 离开点 + 1.2 s。
        let off = f64::from(p.exit_ms + 1200) % (8000.0 / 3.0);
        assert!(off.min(8000.0 / 3.0 - off) <= 2.0, "{p:?}");
    }

    #[test]
    fn vocals_to_the_end_are_never_cut() {
        let a = Song {
            voice: vec![(20.0, 179.9)],
            ..Default::default()
        };
        let p = run(
            &a,
            &Song {
                bpm: 97.0,
                ..Default::default()
            },
        );
        assert_eq!((p.tier, p.reason), (TIER_PLAIN, REASON_NO_POINT), "{p:?}");
    }

    #[test]
    fn rubato_or_beatless_music_has_no_bar_point() {
        for a in [
            Song {
                jitter: 60.0,
                ..Default::default()
            },
            Song {
                beats: false,
                drums: false,
                ..Default::default()
            },
        ] {
            let p = run(&a, &Song::default());
            assert_eq!((p.tier, p.reason), (TIER_PLAIN, REASON_NO_POINT), "{p:?}");
        }
    }

    #[test]
    fn without_a_vocal_stem_only_a_clearly_empty_band_counts_as_no_vocals() {
        // 人声频段的包络：−40 dB 附近 = 在唱；前后响度见各例。
        let level = |db: f32| ((db + 100.0) / 70.0).powf(1.5);
        let make = |tail_band: f32, tail_loud: f32| {
            let mut a = Song {
                loud: Box::new(move |t| if t < 165.0 { -12.0 } else { tail_loud }),
                ..Default::default()
            }
            .build();
            a.flags = 0;
            for (i, v) in a.vocal.iter_mut().enumerate() {
                *v = level(if i as f64 / FPS < 165.0 {
                    -40.0
                } else {
                    tail_band
                });
            }
            a
        };
        let last = |a: &Analysis| Profile::new(a).unwrap().last_voice.unwrap();
        // 只剩贝斯和鼓：频段掉 20 dB、总响度几乎不变。
        assert!(last(&make(-60.0, -14.0)) < 165_500.0);
        // 轻声唱完最后一句：频段和总响度一起掉，占比没降 → 还算人声。
        assert!(last(&make(-60.0, -32.0)) > 179_000.0);
        // 全乐队的尾奏分不清，当人声。
        assert!(last(&make(-44.0, -12.0)) > 179_000.0);
    }

    #[test]
    fn unusable_inputs_say_why() {
        let good = Song::default().build();
        let reason = |a: &Analysis, b: &Analysis, d: u32| {
            let p = plan(a, b, d, 4000);
            assert_eq!(p.tier, TIER_PLAIN);
            p.reason
        };
        let mut old = good.clone();
        old.loudness_db.clear();
        assert_eq!(reason(&old, &good, 0), REASON_INCOMPLETE);
        let mut partial = good.clone();
        partial.flags |= FLAG_STEMS_PARTIAL;
        assert_eq!(reason(&good, &partial, 0), REASON_INCOMPLETE);
        let silent = Song {
            loud: Box::new(|_| -127.5),
            ..Default::default()
        };
        assert_eq!(reason(&silent.build(), &good, 0), REASON_INCOMPLETE);
        let short = Song {
            secs: 40.0,
            ..Default::default()
        };
        assert_eq!(reason(&good, &short.build(), 0), REASON_TOO_SHORT);
        let long = Song {
            secs: 1200.0,
            ..Default::default()
        };
        assert_eq!(reason(&long.build(), &good, 0), REASON_TOO_LONG);
        assert_eq!(reason(&good, &good, 180_200), REASON_DURATION_MISMATCH);
        assert_ne!(plan(&good, &good, 180_050, 4000).tier, TIER_PLAIN);
    }

    /// 任意组合下方案都在界内，且 A / B 两级不切人声。
    #[test]
    fn every_plan_stays_within_the_limits() {
        let mut plans = 0;
        let mut seed = 1u32;
        let mut next = |lo: f64, hi: f64| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            lo + (hi - lo) * f64::from(seed >> 8) / f64::from(1u32 << 24)
        };
        for _ in 0..400 {
            let mut song = || {
                let secs = next(61.0, 300.0).round();
                let end = next(0.5, 1.0) * secs;
                let (quiet, fade, head) = (next(0.0, 1.0), next(0.5, 15.0), next(0.0, 12.0));
                let tail = secs - next(0.0, 10.0);
                Song {
                    secs,
                    bpm: next(60.0, 180.0),
                    meter: if next(0.0, 1.0) < 0.3 { 3 } else { 4 },
                    first_beat: next(0.0, 2.0),
                    drums: next(0.0, 1.0) < 0.6,
                    jitter: next(0.0, 25.0),
                    beats: next(0.0, 1.0) < 0.85,
                    loud: Box::new(move |t| {
                        if t > tail || (quiet > 0.6 && t < head) {
                            -90.0
                        } else if quiet < 0.3 && t > tail - fade {
                            -12.0 - 45.0 * ((t - tail + fade) / fade) as f32
                        } else {
                            -12.0
                        }
                    }),
                    voice: vec![(next(0.0, 20.0), end)],
                    sections: vec![next(0.0, 15.0), next(0.6, 1.0) * secs],
                }
                .build()
            };
            let (a, b) = (song(), song());
            let p = plan(&a, &b, a.duration_ms, 4000);
            if p.tier == TIER_PLAIN {
                continue;
            }
            plans += 1;
            let (pa, pb) = (Profile::new(&a).unwrap(), Profile::new(&b).unwrap());
            assert!(within_limits(&p, &pa, &pb), "{p:?}");
            assert!(p.exit_ms + p.overlap_ms <= a.duration_ms);
        }
        assert!(plans > 150, "{plans} plans");
    }

    /// 真音频走一遍：合成鼓点 → 分析 → 选点。
    #[test]
    fn synthetic_audio_end_to_end() {
        use crate::music_analysis::pipeline::{ModelPaths, analyze, tests as pt};
        let mut sink = pt::Collect::new();
        let mut analyse = |bpm: f64| {
            let pcm = pt::synthetic_song(64.0, bpm);
            analyze(&pcm, &ModelPaths::default(), None, &mut sink).unwrap()
        };
        let (a, b) = (analyse(120.0), analyse(120.0));
        let p = Profile::new(&a).unwrap();
        let g = p.grid(30_000.0, 50_000.0).expect("steady drums");
        assert!(
            (60_000.0 / g.period / 120.0 - 1.0).abs() < 0.001,
            "{}",
            g.period
        );
        // 440 Hz 长音落在人声频段之外，但没有分轨时不敢断言没人声：不裁。
        let made = plan(&a, &b, 64_000, 4000);
        assert!(
            made.tier == TIER_PLAIN || made.exit_ms >= 38_400,
            "{made:?}"
        );
    }
}
