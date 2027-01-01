//! 歌曲衔接选点用的单曲画像：首尾静音、自带淡出、人声、局部节拍、段落边界。全部从一份 [Analysis] 现算，
//! 不落盘（唯一要存的新数据是 [loudness_db]：别的包络都做过整首自适应，当不了绝对响度）。
//!
//! 时间单位一律毫秒（f64），响度单位 dBFS。

use super::features::SAMPLE_RATE;
use super::format::{Analysis, FLAG_DRUMLESS, FLAG_VOCAL_MODEL};

/// 响度一帧的长度。
pub(crate) const LOUD_MS: f64 = 100.0;
/// 响度下限（格式能存的最小值）。
const FLOOR_DB: f32 = -127.5;

/// 22.05 kHz 单声道 → 每 100 ms 一帧的 RMS（dBFS）。不足一帧的尾巴也算一帧。
pub(crate) fn loudness_db(mono: &[f32]) -> Vec<f32> {
    mono.chunks(SAMPLE_RATE / 10)
        .map(|c| {
            let sum: f64 = c.iter().map(|v| f64::from(*v) * f64::from(*v)).sum();
            ((10.0 * (sum / c.len() as f64 + 1e-13).log10()) as f32).clamp(FLOOR_DB, 0.0)
        })
        .collect()
}

/// 低于它当静音：绝对 −55 dBFS，整体很轻的录音再往下让（主体以下 35 dB）。
const SILENCE_DB: f32 = -55.0;
const SILENCE_BELOW_BODY_DB: f32 = 35.0;

/// 没有人声轨时，人声频段（1–3.5 kHz）要同时比「整首响的时候」低这么多、且在总响度里的占比比平时低这么多，
/// 才敢说这里没人声。轻声唱的尾句满足前一条、不满足后一条（占比不降反升），算有人声。
const VOICE_BAND_DROP_DB: f32 = 9.0;
const VOICE_SHARE_DROP_DB: f32 = 5.0;
/// 有人声轨时的门槛（0–1，量程 28 dB）：串音一般到不了。
const VOICE_STEM_LEVEL: f32 = 0.2;
/// 连续这么多帧才算一段人声。
const VOICE_MIN_FRAMES: usize = 3;

/// 自带淡出：尾部比主体低到 [FADE_DROP_DB] 之后还要再落这么久才静下来，中途不回升超过 [FADE_RISE_DB]。
const FADE_DROP_DB: f32 = 12.0;
const FADE_MIN_MS: f64 = 2500.0;
const FADE_RISE_DB: f32 = 3.0;

/// 局部节拍拟合至少要这么多拍。
const GRID_MIN_BEATS: usize = 12;
/// 拍点对拟合直线的均方根残差上限（毫秒）：量化误差约 4 ms，真人演奏的稳定段落在十几毫秒内。
const GRID_MAX_RESIDUAL_MS: f64 = 18.0;
/// 拍上起音至少是拍间的这么多倍。
const GRID_MIN_CONTRAST: f64 = 1.5;
/// 每拍平均这么多个像样的鼓点才算「鼓重」。
const HEAVY_HITS_PER_BEAT: f64 = 0.6;
const HEAVY_HIT_STRENGTH: f32 = 0.25;

/// 段落对比看边界前后各这么长。
const SECTION_MS: f64 = 4000.0;

fn quantile(v: &[f32], q: f64) -> f32 {
    if v.is_empty() {
        return FLOOR_DB;
    }
    let mut s = v.to_vec();
    s.sort_by(f32::total_cmp);
    s[((s.len() - 1) as f64 * q).round() as usize]
}

/// 一段里稳定的节拍：第 `i` 拍在 `origin + i · period`（最小二乘拟合，不受单拍量化误差影响）。
#[derive(Clone, Debug)]
pub(crate) struct LocalGrid {
    pub(crate) period: f64,
    origin: f64,
    /// 鼓点密集。
    pub(crate) heavy: bool,
}

impl LocalGrid {
    /// 离 [ms] 最近的那一拍（落在拟合直线上）。
    pub(crate) fn snap(&self, ms: f64) -> f64 {
        self.origin + ((ms - self.origin) / self.period).round() * self.period
    }
}

pub(crate) struct Profile<'a> {
    a: &'a Analysis,
    pub(crate) duration: f64,
    /// 第一个 / 最后一个出声的时刻。
    pub(crate) sound_start: f64,
    pub(crate) sound_end: f64,
    /// 第一段人声的开头、最后一段人声的结尾；整首没有人声为 None。
    pub(crate) first_voice: Option<f64>,
    pub(crate) last_voice: Option<f64>,
    /// 自带淡出：从这里起已经比主体低 [FADE_DROP_DB]，之后一路落到静音。
    pub(crate) fade_from: Option<f64>,
}

impl<'a> Profile<'a> {
    /// 整首静音 / 没有响度数据为 None。
    pub(crate) fn new(a: &'a Analysis) -> Option<Self> {
        let loud = &a.loudness_db;
        let body = quantile(loud, 0.7);
        // 不低于量化底：整首静音时主体响度就是底，减下去会把静音当成有声。
        let silence = SILENCE_DB.min(body - SILENCE_BELOW_BODY_DB).max(FLOOR_DB);
        let first = loud.iter().position(|v| *v > silence)?;
        let last = loud.iter().rposition(|v| *v > silence)?;
        let duration = f64::from(a.duration_ms);
        let sound_end = ((last + 1) as f64 * LOUD_MS).min(duration);
        let voiced = voiced_frames(a, silence, body);
        let runs = voice_runs(&voiced);
        Some(Self {
            a,
            duration,
            sound_start: first as f64 * LOUD_MS,
            sound_end,
            first_voice: runs.map(|(s, _)| s as f64 * LOUD_MS),
            last_voice: runs.map(|(_, e)| (e as f64 * LOUD_MS).min(sound_end)),
            fade_from: fade_start(loud, first, last),
        })
    }

    /// 小节首拍（毫秒，升序）里落在 [from, to] 的。
    pub(crate) fn downbeats(&self, from: f64, to: f64) -> Vec<f64> {
        self.a
            .downbeats_ms
            .iter()
            .map(|t| f64::from(*t))
            .filter(|t| (from..=to).contains(t))
            .collect()
    }

    pub(crate) fn beats_per_bar(&self) -> u32 {
        self.a.beats_per_bar
    }

    /// [from, to] 这一段的节拍；不稳 / 听不出拍子为 None。
    pub(crate) fn grid(&self, from: f64, to: f64) -> Option<LocalGrid> {
        let beats: Vec<f64> = self
            .a
            .beats_ms
            .iter()
            .map(|t| f64::from(*t))
            .filter(|t| (from..=to).contains(t))
            .collect();
        let n = beats.len();
        if n < GRID_MIN_BEATS {
            return None;
        }
        let mi = (n - 1) as f64 / 2.0;
        let mt = beats.iter().sum::<f64>() / n as f64;
        let (mut num, mut den) = (0.0, 0.0);
        for (i, t) in beats.iter().enumerate() {
            let d = i as f64 - mi;
            num += d * (t - mt);
            den += d * d;
        }
        let period = num / den;
        let origin = mt - mi * period;
        let residual = (beats
            .iter()
            .enumerate()
            .map(|(i, t)| (t - origin - i as f64 * period).powi(2))
            .sum::<f64>()
            / n as f64)
            .sqrt();
        if period <= 0.0 || residual > GRID_MAX_RESIDUAL_MS {
            return None;
        }
        let (mut on, mut off) = (0.0, 0.0);
        for i in 0..n {
            let t = origin + i as f64 * period;
            on += self.onset_near(t);
            off += [0.25, 0.5, 0.75]
                .iter()
                .map(|q| self.onset_near(t + q * period))
                .sum::<f64>()
                / 3.0;
        }
        if on < GRID_MIN_CONTRAST * (off + 0.02 * n as f64) {
            return None;
        }
        let hits = self
            .a
            .hits_ms
            .iter()
            .zip(&self.a.hit_strength)
            .filter(|(t, s)| (from..=to).contains(&f64::from(**t)) && **s >= HEAVY_HIT_STRENGTH)
            .count();
        Some(LocalGrid {
            period,
            origin,
            heavy: self.a.flags & FLAG_DRUMLESS == 0
                && hits as f64 >= HEAVY_HITS_PER_BEAT * n as f64,
        })
    }

    /// [ms] 前后约 23 ms 里最强的起音。
    fn onset_near(&self, ms: f64) -> f64 {
        let at = (ms / 1000.0 * f64::from(self.a.frame_rate)).round() as i64;
        (at - 2..=at + 2)
            .filter_map(|i| usize::try_from(i).ok().and_then(|i| self.a.onset.get(i)))
            .fold(0.0f64, |m, v| m.max(f64::from(*v)))
    }

    /// [ms] 前后两段听起来差多少（各频段能量、节奏强度、响度的平均值之差的模；0 = 一样）。
    pub(crate) fn novelty(&self, ms: f64) -> f64 {
        let a = self.a;
        let fps = f64::from(a.frame_rate) / 1000.0;
        let change = |series: &[f32], rate: f64| -> f64 {
            mean(series, (ms - SECTION_MS) * rate, ms * rate)
                - mean(series, ms * rate, (ms + SECTION_MS) * rate)
        };
        let bands: f64 = [&a.low, &a.low_mid, &a.upper_mid, &a.high, &a.onset]
            .iter()
            .map(|s| change(s, fps).powi(2))
            .sum();
        let loud = (self.loudness_change(ms) / 20.0).clamp(-1.0, 1.0);
        (bands + loud * loud).sqrt()
    }

    /// 过了 [ms] 之后比之前响多少（dB）。
    pub(crate) fn loudness_change(&self, ms: f64) -> f64 {
        let l = &self.a.loudness_db;
        let at = ms / LOUD_MS;
        let w = SECTION_MS / LOUD_MS;
        mean(l, at, at + w) - mean(l, at - w, at)
    }
}

/// 一段的平均值（边界钳进序列里；空段为 0）。
fn mean(series: &[f32], from: f64, to: f64) -> f64 {
    let lo = (from.max(0.0).round() as usize).min(series.len());
    let hi = (to.max(0.0).round() as usize).clamp(lo, series.len());
    if hi == lo {
        return 0.0;
    }
    series[lo..hi].iter().map(|v| f64::from(*v)).sum::<f64>() / (hi - lo) as f64
}

/// 每 100 ms 有没有人声。宁可把乐器当成人声（少裁一点），不把人声当成乐器。
fn voiced_frames(a: &Analysis, silence: f32, body: f32) -> Vec<bool> {
    let per = f64::from(a.frame_rate) * LOUD_MS / 1000.0;
    let level: Vec<f32> = (0..a.loudness_db.len())
        .map(|i| mean(&a.vocal, i as f64 * per, (i + 1) as f64 * per) as f32)
        .collect();
    if a.flags & FLAG_VOCAL_MODEL != 0 {
        return level
            .iter()
            .zip(&a.loudness_db)
            .map(|(v, l)| *l > silence && *v > VOICE_STEM_LEVEL)
            .collect();
    }
    // 包络是 ((dB + 100) / 70)^1.5：换回 dB。整首固定的自适应增益只是一个常数偏移，比较时抵消。
    let band: Vec<f32> = level
        .iter()
        .map(|v| v.powf(1.0 / 1.5) * 70.0 - 100.0)
        .collect();
    let typical: Vec<(f32, f32)> = band
        .iter()
        .zip(&a.loudness_db)
        .filter(|(_, l)| **l > body - 20.0)
        .map(|(b, l)| (*b, b - l))
        .collect();
    let band_ref = quantile(&typical.iter().map(|v| v.0).collect::<Vec<_>>(), 0.75);
    let share_ref = quantile(&typical.iter().map(|v| v.1).collect::<Vec<_>>(), 0.5);
    band.iter()
        .zip(&a.loudness_db)
        .map(|(b, l)| {
            *l > silence
                && !(*b < band_ref - VOICE_BAND_DROP_DB && b - l < share_ref - VOICE_SHARE_DROP_DB)
        })
        .collect()
}

/// 第一段人声的起始帧与最后一段人声的结束帧（不含）。
fn voice_runs(voiced: &[bool]) -> Option<(usize, usize)> {
    let mut found: Option<(usize, usize)> = None;
    let mut start = 0;
    for i in 0..=voiced.len() {
        if i < voiced.len() && voiced[i] {
            continue;
        }
        if i - start >= VOICE_MIN_FRAMES {
            found = Some((found.map_or(start, |f| f.0), i));
        }
        start = i + 1;
    }
    found
}

/// 自带淡出的起点（毫秒）：见 [Profile::fade_from]。
fn fade_start(loud: &[f32], first: usize, last: usize) -> Option<f64> {
    // 1 秒滑动平均（按 dB 平均，鼓点之间的空隙不至于把它拉垮）。
    let smooth = |i: usize| mean(loud, i as f64 - 5.0, i as f64 + 5.0) as f32;
    let from = last.saturating_sub(600).max(first);
    let to = last.saturating_sub(150).max(from);
    let body = quantile(&loud[from..=to], 0.7);
    let at = (first..=last)
        .rev()
        .find(|i| smooth(*i) >= body - FADE_DROP_DB)?
        + 1;
    if (last + 1).saturating_sub(at) as f64 * LOUD_MS < FADE_MIN_MS {
        return None;
    }
    let mut low = smooth(at);
    for i in at..=last {
        let v = smooth(i);
        if v > low + FADE_RISE_DB {
            return None;
        }
        low = low.min(v);
    }
    Some(at as f64 * LOUD_MS)
}
