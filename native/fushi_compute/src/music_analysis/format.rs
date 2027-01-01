//! 结果文件格式（`.fma`，小端）。Dart 侧（`fushi/lib/src/media/music/analysis/music_audio_analysis.dart`）
//! 整份读进来、按偏移切 TypedData 视图，逐帧取值不跨 FFI。**改布局必须升 [FORMAT_VERSION]**（两侧同改）。
//!
//! ```text
//! 偏移  类型   含义
//!  0    [u8;4] 魔数 "FMA1"
//!  4    u32    格式版本 = FORMAT_VERSION（读侧同时认 1：没有重音段，按中性值补）
//!  8    u32    flags（FLAG_*）
//! 12    f32    包络帧率（帧 / 秒，22050 / 256）
//! 16    u32    包络帧数 F
//! 20    f32    BPM（0 = 未知）
//! 24    u32    每小节拍数
//! 28    u32    拍点数 B
//! 32    u32    强拍数 D
//! 36    u32    鼓点数 H
//! 40    u32    人声起音数 V
//! 44    u32    时长（毫秒）
//! 48    u32    分析管线版本（PIPELINE_VERSION）
//! 52    f32    整曲动感系数 track_scale（0.45–1；v1 文件读作 1）            ← v2
//! 56    u32    分离进度：FLAG_STEMS_PARTIAL 时鼓点 / 人声只覆盖到这一毫秒  ← v2
//! 60    u32    响度帧数 L（每帧 100 ms；v3 及更早为 0）                          ← v4
//! 64    u8[F] × 6  包络：power、low、mid、high、onset、vocal（各 F 字节，0–255 ↔ 0–1），总长补齐到 4 的倍数
//!       i32[B] 拍点（毫秒，升序）
//!       i32[D] 强拍（毫秒，升序，拍点子集）
//!       i32[H] 鼓点时间（毫秒，升序）
//!       u8[H]  鼓点强度（0–255）
//!       u8[H]  鼓点类别（0 底鼓 / 1 军鼓 / 2 镲片），之后补齐到 4 的倍数
//!       i32[V] 人声起音（毫秒，升序）
//!       u8[B]  每拍重音 impact（0–255 ↔ 0–1）                              ← v2 起
//!       u8[B]  每拍低频占比 / u8[B] 中频占比 / u8[B] 高频占比
//!       u8[B]  每拍标志（bit0 rhythmic：这一拍有节奏可打；bit1 pulse：听感拍），之后补齐到 4 的倍数
//!       u8[F] × 2  分开的中频包络：low_mid（folia `lowMid` 150–400 Hz）、upper_mid（folia `mid`
//!              400–1200 Hz），之后补齐到 4 的倍数                         ← v3 起（v1 / v2 读作合并的 mid）
//!       u8[L]  绝对响度（每 100 ms 一帧的 RMS，dBFS = −值 / 2），之后补齐到 4 的倍数 ← v4 起（歌曲衔接选点用）
//! ```

/// 魔数。
pub(crate) const MAGIC: &[u8; 4] = b"FMA1";
/// 文件布局版本（v2：加每拍重音段与 track_scale / 分离进度两个头字段；v3：文件尾加分开的两段中频包络；
/// v4：再加一段绝对响度）。
pub const FORMAT_VERSION: u32 = 4;
/// 仍能读的最老布局。
pub(crate) const OLDEST_FORMAT_VERSION: u32 = 1;
/// 分析算法版本：改了常数 / 算法就升，Dart 侧据此判旧缓存不完整、补算（旧文件照样先拿来用）。
/// 3：结果多出分开的两段中频（旧结果补算一次才有）。4：多出绝对响度。
pub const PIPELINE_VERSION: u32 = 4;
/// 模型拍点那一步（Beat This! + 按 logit 算的重音）最近一次改动在哪个管线版本：不旧于它的结果直接沿用，
/// 只补算便宜的 DSP 部分。只有改了这一步才跟着 [PIPELINE_VERSION] 升。
pub(crate) const BEATS_STEP_VERSION: u32 = 3;
/// 头长。
pub(crate) const HEADER_BYTES: usize = 64;

/// 拍点来自 Beat This!（否则是 DSP 退路）。
pub const FLAG_BEATS_MODEL: u32 = 1 << 0;
/// 鼓点来自 htdemucs 鼓轨（否则是 HPSS 打击成分）。
pub const FLAG_DRUMS_MODEL: u32 = 1 << 1;
/// 人声来自 htdemucs 人声轨（否则是混音的人声频段）。
pub const FLAG_VOCAL_MODEL: u32 = 1 << 2;
/// 判为没鼓的歌（只在鼓轨路径上判；鼓点表为空）。
pub const FLAG_DRUMLESS: u32 = 1 << 3;
/// htdemucs 还在分：鼓点 / 人声只到 `stems_until_ms`，之后仍是 DSP 的（逐段刷新，最后一次清掉）。
pub const FLAG_STEMS_PARTIAL: u32 = 1 << 4;

/// 每拍标志位。
pub(crate) const BEAT_RHYTHMIC: u8 = 1 << 0;
pub(crate) const BEAT_PULSE: u8 = 1 << 1;

/// 一首歌的完整结果。
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct Analysis {
    pub(crate) flags: u32,
    pub(crate) frame_rate: f32,
    /// 六条包络（0–1）：power、low、mid、high、onset、vocal。
    pub(crate) power: Vec<f32>,
    pub(crate) low: Vec<f32>,
    pub(crate) mid: Vec<f32>,
    pub(crate) high: Vec<f32>,
    pub(crate) onset: Vec<f32>,
    pub(crate) vocal: Vec<f32>,
    /// folia `lowMid`^2（150–400 Hz）与 folia `mid`^2（400–1200 Hz）；[mid] 是两者均值的平方。
    /// 读 v1 / v2 文件时两条都等于 [mid]。
    pub(crate) low_mid: Vec<f32>,
    pub(crate) upper_mid: Vec<f32>,
    pub(crate) bpm: Option<f64>,
    pub(crate) beats_per_bar: u32,
    pub(crate) beats_ms: Vec<i32>,
    pub(crate) downbeats_ms: Vec<i32>,
    pub(crate) hits_ms: Vec<i32>,
    pub(crate) hit_strength: Vec<f32>,
    pub(crate) hit_kind: Vec<u8>,
    pub(crate) vocal_onsets_ms: Vec<i32>,
    pub(crate) duration_ms: u32,
    /// 每拍重音（长度 = 拍点数）与整曲动感系数。
    pub(crate) accents: Accents,
    /// FLAG_STEMS_PARTIAL 时分离已覆盖到的毫秒。
    pub(crate) stems_until_ms: u32,
    /// 每 100 ms 一帧的绝对响度（RMS，dBFS，−127.5–0）；v3 及更早的文件为空。
    pub(crate) loudness_db: Vec<f32>,
    /// 写这份结果的管线版本（encode 总写当前版本；decode 读回文件里的）。
    pub(crate) pipeline_version: u32,
}

impl Default for Analysis {
    fn default() -> Self {
        Self {
            flags: 0,
            frame_rate: 0.0,
            power: Vec::new(),
            low: Vec::new(),
            mid: Vec::new(),
            high: Vec::new(),
            onset: Vec::new(),
            vocal: Vec::new(),
            low_mid: Vec::new(),
            upper_mid: Vec::new(),
            bpm: None,
            beats_per_bar: 0,
            beats_ms: Vec::new(),
            downbeats_ms: Vec::new(),
            hits_ms: Vec::new(),
            hit_strength: Vec::new(),
            hit_kind: Vec::new(),
            vocal_onsets_ms: Vec::new(),
            duration_ms: 0,
            accents: Accents::neutral(0),
            stems_until_ms: 0,
            loudness_db: Vec::new(),
            pipeline_version: PIPELINE_VERSION,
        }
    }
}

use super::accents::Accents;

fn q8(v: f32) -> u8 {
    (v.clamp(0.0, 1.0) * 255.0).round() as u8
}

fn pad4(out: &mut Vec<u8>) {
    while out.len() % 4 != 0 {
        out.push(0);
    }
}

/// 秒 → 毫秒（四舍五入）。
pub(crate) fn ms(seconds: f64) -> i32 {
    (seconds * 1000.0).round() as i32
}

impl Analysis {
    pub(crate) fn frames(&self) -> usize {
        self.power.len()
    }

    pub(crate) fn encode(&self) -> Vec<u8> {
        let f = self.frames();
        let h = self.hits_ms.len();
        let mut out = Vec::with_capacity(
            HEADER_BYTES + 6 * f + 4 * (self.beats_ms.len() + self.downbeats_ms.len()) + 6 * h + 8,
        );
        out.extend_from_slice(MAGIC);
        for v in [FORMAT_VERSION, self.flags] {
            out.extend_from_slice(&v.to_le_bytes());
        }
        out.extend_from_slice(&self.frame_rate.to_le_bytes());
        out.extend_from_slice(&(f as u32).to_le_bytes());
        out.extend_from_slice(&(self.bpm.unwrap_or(0.0) as f32).to_le_bytes());
        for v in [
            self.beats_per_bar,
            self.beats_ms.len() as u32,
            self.downbeats_ms.len() as u32,
            h as u32,
            self.vocal_onsets_ms.len() as u32,
            self.duration_ms,
            PIPELINE_VERSION,
        ] {
            out.extend_from_slice(&v.to_le_bytes());
        }
        out.extend_from_slice(&self.accents.track_scale.to_le_bytes());
        out.extend_from_slice(&self.stems_until_ms.to_le_bytes());
        out.extend_from_slice(&(self.loudness_db.len() as u32).to_le_bytes());
        out.resize(HEADER_BYTES, 0);
        for series in [
            &self.power,
            &self.low,
            &self.mid,
            &self.high,
            &self.onset,
            &self.vocal,
        ] {
            debug_assert_eq!(series.len(), f);
            out.extend(series.iter().map(|v| q8(*v)));
        }
        pad4(&mut out);
        for list in [&self.beats_ms, &self.downbeats_ms, &self.hits_ms] {
            for v in list.iter() {
                out.extend_from_slice(&v.to_le_bytes());
            }
        }
        out.extend(self.hit_strength.iter().map(|v| q8(*v)));
        out.extend_from_slice(&self.hit_kind);
        pad4(&mut out);
        for v in &self.vocal_onsets_ms {
            out.extend_from_slice(&v.to_le_bytes());
        }
        let acc = &self.accents;
        let b = self.beats_ms.len();
        debug_assert_eq!(acc.impact.len(), b);
        for series in [&acc.impact, &acc.low, &acc.mid, &acc.high] {
            out.extend((0..b).map(|i| q8(series.get(i).copied().unwrap_or(1.0))));
        }
        out.extend((0..b).map(|i| {
            let r = acc.rhythmic.get(i).copied().unwrap_or(true);
            let p = acc.pulse.get(i).copied().unwrap_or(true);
            (if r { BEAT_RHYTHMIC } else { 0 }) | (if p { BEAT_PULSE } else { 0 })
        }));
        pad4(&mut out);
        for series in [&self.low_mid, &self.upper_mid] {
            // 缺这两条（只有合并 mid 的旧结果）时按 mid 写，读侧与读旧文件一致。
            let src = if series.len() == f { series } else { &self.mid };
            out.extend(src.iter().map(|v| q8(*v)));
        }
        pad4(&mut out);
        out.extend(
            self.loudness_db
                .iter()
                .map(|v| (-2.0 * v).round().clamp(0.0, 255.0) as u8),
        );
        pad4(&mut out);
        out
    }

    /// 读回（测试与「已有结果再补模型那一步」用）。格式不对为 None。
    pub(crate) fn decode(bytes: &[u8]) -> Option<Self> {
        if bytes.len() < HEADER_BYTES || &bytes[0..4] != MAGIC {
            return None;
        }
        let u32_at = |o: usize| u32::from_le_bytes(bytes[o..o + 4].try_into().unwrap());
        let f32_at = |o: usize| f32::from_le_bytes(bytes[o..o + 4].try_into().unwrap());
        let version = u32_at(4);
        if !(OLDEST_FORMAT_VERSION..=FORMAT_VERSION).contains(&version) {
            return None;
        }
        let f = u32_at(16) as usize;
        let (b, d, h, v) = (
            u32_at(28) as usize,
            u32_at(32) as usize,
            u32_at(36) as usize,
            u32_at(40) as usize,
        );
        let env_end = HEADER_BYTES + (6 * f).div_ceil(4) * 4;
        let times_end = env_end + 4 * (b + d + h);
        let hits_end = times_end + (2 * h).div_ceil(4) * 4;
        let onsets_end = hits_end + 4 * v;
        let accents_end = if version >= 2 {
            onsets_end + 5 * b
        } else {
            onsets_end
        };
        let mids_start = accents_end.div_ceil(4) * 4;
        let mids_end = if version >= 3 {
            mids_start + 2 * f
        } else {
            accents_end
        };
        let loud_start = mids_end.div_ceil(4) * 4;
        let loud = if version >= 4 { u32_at(60) as usize } else { 0 };
        if bytes.len() < mids_end || (loud > 0 && bytes.len() < loud_start + loud) {
            return None;
        }
        let series = |i: usize| -> Vec<f32> {
            bytes[HEADER_BYTES + i * f..HEADER_BYTES + (i + 1) * f]
                .iter()
                .map(|b| f32::from(*b) / 255.0)
                .collect()
        };
        let ints = |from: usize, n: usize| -> Vec<i32> {
            (0..n)
                .map(|k| {
                    i32::from_le_bytes(bytes[from + 4 * k..from + 4 * k + 4].try_into().unwrap())
                })
                .collect()
        };
        let bpm = f32_at(20);
        let tail = |i: usize| -> Vec<f32> {
            bytes[mids_start + i * f..mids_start + (i + 1) * f]
                .iter()
                .map(|b| f32::from(*b) / 255.0)
                .collect()
        };
        let (low_mid, upper_mid) = if version >= 3 {
            (tail(0), tail(1))
        } else {
            (series(2), series(2))
        };
        let accents = if version >= 2 {
            let q = |i: usize| -> Vec<f32> {
                bytes[onsets_end + i * b..onsets_end + (i + 1) * b]
                    .iter()
                    .map(|v| f32::from(*v) / 255.0)
                    .collect()
            };
            let flags = &bytes[onsets_end + 4 * b..onsets_end + 5 * b];
            Accents {
                impact: q(0),
                low: q(1),
                mid: q(2),
                high: q(3),
                rhythmic: flags.iter().map(|f| f & BEAT_RHYTHMIC != 0).collect(),
                pulse: flags.iter().map(|f| f & BEAT_PULSE != 0).collect(),
                track_scale: f32_at(52),
            }
        } else {
            Accents::neutral(b)
        };
        Some(Self {
            flags: u32_at(8),
            frame_rate: f32_at(12),
            power: series(0),
            low: series(1),
            mid: series(2),
            high: series(3),
            onset: series(4),
            vocal: series(5),
            low_mid,
            upper_mid,
            bpm: (bpm > 0.0).then_some(f64::from(bpm)),
            beats_per_bar: u32_at(24),
            beats_ms: ints(env_end, b),
            downbeats_ms: ints(env_end + 4 * b, d),
            hits_ms: ints(env_end + 4 * (b + d), h),
            hit_strength: bytes[times_end..times_end + h]
                .iter()
                .map(|v| f32::from(*v) / 255.0)
                .collect(),
            hit_kind: bytes[times_end + h..times_end + 2 * h].to_vec(),
            vocal_onsets_ms: ints(hits_end, v),
            duration_ms: u32_at(44),
            accents,
            stems_until_ms: if version >= 2 { u32_at(56) } else { 0 },
            loudness_db: if loud > 0 {
                bytes[loud_start..loud_start + loud]
                    .iter()
                    .map(|v| -f32::from(*v) / 2.0)
                    .collect()
            } else {
                Vec::new()
            },
            pipeline_version: u32_at(48),
        })
    }
}

/// 原子写：先写同目录临时文件再改名，读者永远看不到半截文件。
pub(crate) fn write_atomic(path: &std::path::Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    std::fs::write(&tmp, bytes)?;
    if let Err(e) = std::fs::rename(&tmp, path) {
        // Windows：目标被别的句柄占着时 rename 会失败；先删再改名。
        let _ = std::fs::remove_file(path);
        std::fs::rename(&tmp, path).map_err(|_| e)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip() {
        let a = Analysis {
            flags: FLAG_BEATS_MODEL | FLAG_DRUMLESS,
            frame_rate: 86.132_81,
            power: vec![0.0, 0.5, 1.0],
            low: vec![1.0, 0.0, 0.2],
            mid: vec![0.1, 0.2, 0.3],
            high: vec![0.3, 0.2, 0.1],
            onset: vec![0.0, 1.0, 0.0],
            vocal: vec![0.4, 0.4, 0.4],
            low_mid: vec![0.0, 0.6, 0.2],
            upper_mid: vec![0.9, 0.1, 0.4],
            bpm: Some(128.0),
            beats_per_bar: 4,
            beats_ms: vec![10, 478, 947],
            downbeats_ms: vec![10],
            hits_ms: vec![12, 480],
            hit_strength: vec![1.0, 0.5],
            hit_kind: vec![0, 2],
            vocal_onsets_ms: vec![300],
            duration_ms: 1234,
            accents: Accents {
                impact: vec![1.0, 0.2, 0.6],
                low: vec![0.5, 0.25, 0.0],
                mid: vec![0.25, 0.5, 0.0],
                high: vec![0.25, 0.25, 1.0],
                rhythmic: vec![true, false, true],
                pulse: vec![true, true, false],
                track_scale: 0.8,
            },
            stems_until_ms: 900,
            loudness_db: vec![-12.5, -60.0, -200.0],
            pipeline_version: PIPELINE_VERSION,
        };
        let bytes = a.encode();
        assert_eq!(&bytes[0..4], b"FMA1");
        assert_eq!(bytes.len() % 4, 0);
        let b = Analysis::decode(&bytes).unwrap();
        assert_eq!(b.beats_ms, a.beats_ms);
        assert_eq!(b.downbeats_ms, a.downbeats_ms);
        assert_eq!(b.hits_ms, a.hits_ms);
        assert_eq!(b.hit_kind, a.hit_kind);
        assert_eq!(b.vocal_onsets_ms, a.vocal_onsets_ms);
        assert_eq!(b.flags, a.flags);
        assert_eq!(b.bpm, Some(128.0));
        assert_eq!(b.duration_ms, 1234);
        assert!((b.hit_strength[1] - 0.5).abs() < 0.01);
        assert!((b.power[1] - 0.5).abs() < 0.01);
        assert_eq!(b.frames(), 3);
        assert_eq!(b.accents.rhythmic, a.accents.rhythmic);
        assert_eq!(b.accents.pulse, a.accents.pulse);
        assert!((b.accents.impact[1] - 0.2).abs() < 0.01);
        assert!((b.accents.high[2] - 1.0).abs() < 0.01);
        assert_eq!(b.accents.track_scale, 0.8);
        assert_eq!(b.stems_until_ms, 900);
        assert!((b.low_mid[1] - 0.6).abs() < 0.01);
        assert!((b.upper_mid[0] - 0.9).abs() < 0.01);
        assert_eq!(b.loudness_db, vec![-12.5, -60.0, -127.5]);
        assert_eq!(b.pipeline_version, PIPELINE_VERSION);
    }

    /// v3 文件（没有绝对响度）照样读，响度为空。
    #[test]
    fn reads_version_3_files_without_loudness() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fushi/test/media/music/analysis/fixtures/golden_v3.fma");
        let a = Analysis::decode(&std::fs::read(path).unwrap()).unwrap();
        let g = golden();
        assert_eq!(a.pipeline_version, 3);
        assert_eq!(a.beats_ms, g.beats_ms);
        assert_eq!(a.low_mid, g.low_mid);
        assert!(a.loudness_db.is_empty());
    }

    /// v1 文件（没有重音段）照样读：重音按中性值补，管线版本如实读回（调用方据此判要补算）。
    #[test]
    fn reads_version_1_files_with_neutral_accents() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fushi/test/media/music/analysis/fixtures/golden_v1.fma");
        let a = Analysis::decode(&std::fs::read(path).unwrap()).unwrap();
        let g = golden();
        assert_eq!(a.pipeline_version, 1);
        assert_eq!(a.beats_ms, g.beats_ms);
        assert_eq!(a.vocal_onsets_ms, g.vocal_onsets_ms);
        assert_eq!(a.accents, Accents::neutral(4));
        assert_eq!(a.stems_until_ms, 0);
        assert_eq!(a.low_mid, a.mid);
        assert_eq!(a.upper_mid, a.mid);
    }

    /// v2 文件（没有分开的两段中频）照样读：两段都读作合并的 mid，重音照读。
    #[test]
    fn reads_version_2_files_with_merged_mids() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fushi/test/media/music/analysis/fixtures/golden_v2.fma");
        let a = Analysis::decode(&std::fs::read(path).unwrap()).unwrap();
        let g = golden();
        assert_eq!(a.pipeline_version, 2);
        assert_eq!(a.beats_ms, g.beats_ms);
        assert_eq!(a.accents.rhythmic, g.accents.rhythmic);
        assert_eq!(a.low_mid, a.mid);
        assert_eq!(a.upper_mid, a.mid);
        // 重编码成当前布局后两段中频按 mid 写出。
        let again = Analysis::decode(&a.encode()).unwrap();
        assert_eq!(again.low_mid, a.mid);
    }

    /// 跨语言契约：这份固定结果的编码与 Dart 测试读的夹具逐字节相同
    /// （`fushi/test/media/music/analysis/fixtures/golden.fma`；改布局时设 `FUSHI_MANA_WRITE_GOLDEN=1` 重写，
    /// Dart 侧 `music_audio_analysis_test.dart` 同步改断言）。
    pub(crate) fn golden() -> Analysis {
        Analysis {
            flags: FLAG_BEATS_MODEL | FLAG_DRUMS_MODEL,
            frame_rate: 22050.0 / 256.0,
            power: vec![0.0, 0.5, 1.0, 0.25, 0.0],
            low: vec![1.0, 0.0, 0.2, 0.4, 0.6],
            mid: vec![0.1, 0.2, 0.3, 0.4, 0.5],
            high: vec![0.3, 0.2, 0.1, 0.0, 1.0],
            onset: vec![0.0, 1.0, 0.0, 0.5, 0.0],
            vocal: vec![0.4, 0.4, 0.4, 0.8, 0.8],
            low_mid: vec![0.2, 0.4, 0.6, 0.8, 1.0],
            upper_mid: vec![0.0, 0.1, 0.0, 0.2, 0.0],
            bpm: Some(120.0),
            beats_per_bar: 3,
            beats_ms: vec![0, 500, 1000, 1500],
            downbeats_ms: vec![0, 1500],
            hits_ms: vec![10, 510, 1010],
            hit_strength: vec![1.0, 0.5, 0.25],
            hit_kind: vec![0, 1, 2],
            vocal_onsets_ms: vec![20, 40],
            duration_ms: 58,
            accents: Accents {
                impact: vec![1.0, 0.2, 0.6, 0.0],
                low: vec![0.5, 0.25, 0.0, 1.0],
                mid: vec![0.25, 0.5, 0.0, 0.0],
                high: vec![0.25, 0.25, 1.0, 0.0],
                rhythmic: vec![true, false, true, true],
                pulse: vec![true, true, false, true],
                track_scale: 0.75,
            },
            stems_until_ms: 0,
            loudness_db: vec![-12.0, -60.5],
            pipeline_version: PIPELINE_VERSION,
        }
    }

    #[test]
    fn golden_fixture_matches_dart_side() {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../fushi/test/media/music/analysis/fixtures/golden.fma");
        let bytes = golden().encode();
        if std::env::var("FUSHI_MANA_WRITE_GOLDEN").is_ok() {
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(&path, &bytes).unwrap();
        }
        assert_eq!(
            std::fs::read(&path).unwrap(),
            bytes,
            "regenerate with FUSHI_MANA_WRITE_GOLDEN=1"
        );
    }

    #[test]
    fn rejects_garbage_and_other_versions() {
        assert!(Analysis::decode(b"nope").is_none());
        let mut bytes = Analysis {
            frame_rate: 86.0,
            ..Default::default()
        }
        .encode();
        bytes[4] = 99;
        assert!(Analysis::decode(&bytes).is_none());
    }
}
