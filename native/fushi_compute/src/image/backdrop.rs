//! `ffc_image_backdrop_subject`：横版背景图（剧照 / 横幅）里主体的水平位置。
//!
//! 色块的背景图槽按原比例铺满整高、靠结束侧摆（Dart `FushiCoverBlock`）。16:9 剧照没问题，但
//! MangaBaka / AniList 的横幅宽到 3:1～4.75:1、主体多在正中：靠结束侧铺正好把人物压在起始侧
//! 渐隐与标题下面。Dart 侧把图缩到长边 160 像素交进来，这里判断「简单底色上有没有一个集中的
//! 主体」并给出它的重心与左右缘，摆放算式仍在 Dart（纯布局）。
//!
//! 判据与阈值只在本文件一份（Dart 侧没有镜像常量）：
//! 1. 底色 = 四条边上不透明像素逐通道的中位数；
//! 2. 边缘像素与底色一致的比例不到 [MIN_BORDER_AGREEMENT] → 满幅照片，没有主体；
//! 3. 逐列数与底色差得远（RGB 欧氏距离 > [TOLERANCE]）的不透明像素，列占比不到
//!    [MIN_COLUMN_MASS] 的清零（滤掉版权行这类细文字）；
//! 4. 前景总量过少 / 过多（[MIN_COVERAGE] / [MAX_COVERAGE]）、主体（列质量 5%～95% 分位）
//!    宽过 [MAX_SPAN] → 没有主体。

use crate::{guard, status};

/// 与底色的 RGB 欧氏距离超过它的像素算前景（JPEG / WebP 压缩噪点与轻微渐变都在它以内）。
pub const TOLERANCE: i32 = 40;
/// 低于这个 alpha 的像素不参与（透明区的 RGB 是任意值）：既不算边缘也不算前景。
pub const MIN_ALPHA: u8 = 128;
/// 边缘像素至少这么多与底色一致才算「简单底上的主体」。
pub const MIN_BORDER_AGREEMENT: f64 = 0.6;
/// 一列里前景像素占比低于它视为零（3:1 缩图里一行字只占两三个像素高）。
pub const MIN_COLUMN_MASS: f64 = 0.08;
/// 前景总量占整图的下限：再少是空图。
pub const MIN_COVERAGE: f64 = 0.03;
/// 前景总量占整图的上限：再多说明边缘那圈只是暗角 / 边框、前景铺满全图。
pub const MAX_COVERAGE: f64 = 0.5;
/// 主体最宽占图宽的比例：再宽就是铺满的场景。
pub const MAX_SPAN: f64 = 0.6;
/// 小于这个尺寸的图不判（边缘圈与列统计都没有意义）。
pub const MIN_WIDTH: usize = 8;
pub const MIN_HEIGHT: usize = 4;

/// 主体在图里的水平位置，都是占图宽的比例（0 = 左缘，1 = 右缘），`start <= center <= end`。
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Subject {
    /// 前景质量的重心。
    pub center: f64,
    /// 前景质量 5% 分位处（主体左缘）。
    pub start: f64,
    /// 前景质量 95% 分位处（主体右缘）。
    pub end: f64,
}

fn distance2(a: [u8; 3], b: [u8; 3]) -> i32 {
    let dr = a[0] as i32 - b[0] as i32;
    let dg = a[1] as i32 - b[1] as i32;
    let db = a[2] as i32 - b[2] as i32;
    dr * dr + dg * dg + db * db
}

/// 一个通道的中位数（上中位数，`len / 2` 处）。在计数表上取，不动边缘像素的顺序：
/// 一致率要拿**同一个像素**的三个通道去比，三个通道各自排序会把像素拆散。
fn channel_median(border: &[[u8; 3]], channel: usize) -> u8 {
    let mut histogram = [0usize; 256];
    for p in border {
        histogram[p[channel] as usize] += 1;
    }
    let rank = border.len() / 2;
    let mut seen = 0usize;
    for (value, &count) in histogram.iter().enumerate() {
        seen += count;
        if seen > rank {
            return value as u8;
        }
    }
    255
}

/// 行紧排的非预乘 RGBA8888（`width × height`，`rgba.len() >= width * height * 4`）→ 主体位置；
/// 没有清楚的主体返回 `None`。
pub fn backdrop_subject(rgba: &[u8], width: usize, height: usize) -> Option<Subject> {
    if width < MIN_WIDTH || height < MIN_HEIGHT {
        return None;
    }
    let pixel = |x: usize, y: usize| -> Option<[u8; 3]> {
        let i = (y * width + x) * 4;
        (rgba[i + 3] >= MIN_ALPHA).then(|| [rgba[i], rgba[i + 1], rgba[i + 2]])
    };

    let mut border: Vec<[u8; 3]> = Vec::with_capacity(2 * (width + height));
    for x in 0..width {
        border.extend(pixel(x, 0));
        border.extend(pixel(x, height - 1));
    }
    for y in 1..height - 1 {
        border.extend(pixel(0, y));
        border.extend(pixel(width - 1, y));
    }
    if border.is_empty() {
        return None;
    }
    let background = [
        channel_median(&border, 0),
        channel_median(&border, 1),
        channel_median(&border, 2),
    ];
    let tolerance2 = TOLERANCE * TOLERANCE;
    let agree = border
        .iter()
        .filter(|&&p| distance2(p, background) <= tolerance2)
        .count();
    if (agree as f64) / (border.len() as f64) < MIN_BORDER_AGREEMENT {
        return None;
    }

    let mut mass = vec![0f64; width];
    let mut total = 0f64;
    for (x, slot) in mass.iter_mut().enumerate() {
        let n = (0..height)
            .filter(|&y| pixel(x, y).is_some_and(|p| distance2(p, background) > tolerance2))
            .count();
        let m = n as f64 / height as f64;
        if m < MIN_COLUMN_MASS {
            continue;
        }
        *slot = m;
        total += m;
    }
    let coverage = total / width as f64;
    if total == 0.0 || !(MIN_COVERAGE..=MAX_COVERAGE).contains(&coverage) {
        return None;
    }
    let mut weighted = 0f64;
    let mut acc = 0f64;
    let mut start: Option<f64> = None;
    let mut end: Option<f64> = None;
    for (x, &m) in mass.iter().enumerate() {
        weighted += (x as f64 + 0.5) * m;
        acc += m;
        if start.is_none() && acc >= total * 0.05 {
            start = Some(x as f64 / width as f64);
        }
        if end.is_none() && acc >= total * 0.95 {
            end = Some((x + 1) as f64 / width as f64);
        }
    }
    let center = weighted / total / width as f64;
    let start = start.unwrap_or(0.0).min(center);
    let end = end.unwrap_or(1.0).max(center);
    if end - start > MAX_SPAN {
        return None;
    }
    Some(Subject { center, start, end })
}

/// 行紧排的非预乘 RGBA8888（`width × height`）→ 主体的水平位置（见模块注释）。
///
/// 认出主体：`*out_found = 1`，`out` 写 `[center, start, end]`（占图宽的比例）。没有清楚的主体
/// （含图小于 [MIN_WIDTH] × [MIN_HEIGHT]）：`*out_found = 0`，`out` 不动。两种都返回
/// [status::OK]——「没有主体」是结论，不是失败。`width` / `height` 为 0 返回
/// [status::INVALID_ARGUMENT]，`len` 不够 `width * height * 4` 返回 [status::BUFFER_TOO_SMALL]。
///
/// # Safety
/// `rgba` 按 `len` 可读；`out` 可写 3 个 f64；`out_found` 可写一个 i32。
#[no_mangle]
pub unsafe extern "C" fn ffc_image_backdrop_subject(
    rgba: *const u8,
    len: usize,
    width: u32,
    height: u32,
    out: *mut f64,
    out_found: *mut i32,
) -> i32 {
    guard(|| {
        if rgba.is_null() || out.is_null() || out_found.is_null() {
            return status::NULL_ARGUMENT;
        }
        let (w, h) = (width as usize, height as usize);
        if w == 0 || h == 0 {
            return status::INVALID_ARGUMENT;
        }
        let need = match w.checked_mul(h).and_then(|v| v.checked_mul(4)) {
            Some(v) => v,
            None => return status::INVALID_ARGUMENT,
        };
        if len < need {
            return status::BUFFER_TOO_SMALL;
        }
        match backdrop_subject(std::slice::from_raw_parts(rgba, need), w, h) {
            Some(s) => {
                out.write_unaligned(s.center);
                out.add(1).write_unaligned(s.start);
                out.add(2).write_unaligned(s.end);
                *out_found = 1;
            }
            None => *out_found = 0,
        }
        status::OK
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const W: usize = 160;
    const H: usize = 54;
    const PINK: [u8; 3] = [255, 192, 203];
    const BLUE: [u8; 3] = [0, 0, 255];
    const INK: [u8; 3] = [40, 30, 60];

    fn canvas(color: [u8; 3]) -> Vec<u8> {
        let mut px = vec![255u8; W * H * 4];
        for p in px.chunks_exact_mut(4) {
            p[..3].copy_from_slice(&color);
        }
        px
    }

    fn fill(px: &mut [u8], x0: usize, y0: usize, x1: usize, y1: usize, color: [u8; 3]) {
        for y in y0..y1 {
            for x in x0..x1 {
                px[(y * W + x) * 4..(y * W + x) * 4 + 3].copy_from_slice(&color);
            }
        }
    }

    /// 迁到 Rust 之前 `backdrop_subject.dart` 的边缘一致率算法：三个通道各自原地排序后按下标
    /// 拼三元组去比。只在测试里留着，钉住它与 [backdrop_subject] 在多色边缘上的差别。
    fn agreement_with_channels_sorted_apart(border: &[[u8; 3]]) -> f64 {
        let mut channels: [Vec<u8>; 3] = [0, 1, 2].map(|c| border.iter().map(|p| p[c]).collect());
        for c in &mut channels {
            c.sort_unstable();
        }
        let mid = border.len() / 2;
        let background = [channels[0][mid], channels[1][mid], channels[2][mid]];
        let agree = (0..border.len())
            .filter(|&k| {
                distance2([channels[0][k], channels[1][k], channels[2][k]], background)
                    <= TOLERANCE * TOLERANCE
            })
            .count();
        agree as f64 / border.len() as f64
    }

    #[test]
    fn centred_subject_on_flat_background() {
        let mut px = canvas(PINK);
        fill(&mut px, 60, 8, 100, 50, INK);
        let s = backdrop_subject(&px, W, H).expect("subject");
        assert!((s.center - 0.5).abs() < 0.01, "{s:?}");
        assert!((s.start - 60.0 / 160.0).abs() < 0.02, "{s:?}");
        assert!((s.end - 100.0 / 160.0).abs() < 0.02, "{s:?}");
        assert!(s.start <= s.center && s.center <= s.end);
    }

    #[test]
    fn off_centre_subject_reports_its_own_position() {
        let mut px = canvas(PINK);
        fill(&mut px, 20, 6, 50, 52, INK);
        let s = backdrop_subject(&px, W, H).expect("subject");
        assert!((s.center - 35.0 / 160.0).abs() < 0.01, "{s:?}");
    }

    #[test]
    fn thin_copyright_line_is_ignored() {
        let mut with_line = canvas(PINK);
        fill(&mut with_line, 60, 8, 100, 50, INK);
        let plain = backdrop_subject(&with_line, W, H);
        // 右下角两像素高的一行字：每列只占 2 / 54 < MIN_COLUMN_MASS。
        fill(&mut with_line, 110, 48, 156, 50, INK);
        assert_eq!(backdrop_subject(&with_line, W, H), plain);
        assert!(plain.is_some());
    }

    #[test]
    fn mixed_colour_border_compares_whole_pixels() {
        // 底边左段 127 像素是蓝的，其余边缘是粉的：424 个边缘像素里 297 个（70%）与底色一致。
        let mut px = canvas(PINK);
        fill(&mut px, 60, 8, 100, 50, INK);
        fill(&mut px, 0, H - 1, 127, H, BLUE);
        let s = backdrop_subject(&px, W, H).expect("70% of the border agrees");
        assert!((s.center - 0.5).abs() < 0.01, "{s:?}");

        // 旧算法把同一圈边缘算成 40%（< 0.6）→ 判成满幅照片、不挪。
        let mut border: Vec<[u8; 3]> = Vec::new();
        border.extend(std::iter::repeat_n(BLUE, 127));
        border.extend(std::iter::repeat_n(PINK, 297));
        let old = agreement_with_channels_sorted_apart(&border);
        assert!(old < MIN_BORDER_AGREEMENT, "old algorithm gave {old}");
    }

    #[test]
    fn border_below_agreement_threshold_has_no_subject() {
        // 上下两条边一蓝一粉、左右各半：与底色一致的边缘只有一半上下。
        let mut px = canvas(PINK);
        fill(&mut px, 60, 8, 100, 50, INK);
        fill(&mut px, 0, 0, W, H / 2, BLUE);
        fill(&mut px, 60, 8, 100, 50, INK);
        assert_eq!(backdrop_subject(&px, W, H), None);
    }

    #[test]
    fn full_frame_noise_has_no_subject() {
        // 确定性的伪随机满幅图（LCG）：边缘什么颜色都有。
        let mut px = vec![255u8; W * H * 4];
        let mut state = 0x2026_1214u32;
        for p in px.chunks_exact_mut(4) {
            for c in &mut p[..3] {
                state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                *c = (state >> 24) as u8;
            }
        }
        assert_eq!(backdrop_subject(&px, W, H), None);
    }

    #[test]
    fn empty_overfilled_and_too_wide_have_no_subject() {
        assert_eq!(backdrop_subject(&canvas(PINK), W, H), None);

        let mut overfilled = canvas(PINK);
        fill(&mut overfilled, 4, 2, 156, 52, INK);
        assert_eq!(backdrop_subject(&overfilled, W, H), None);

        // 两块各 20 列、相隔很远：前景总量不多，但 5%～95% 分位跨了大半张图。
        let mut wide = canvas(PINK);
        fill(&mut wide, 10, 8, 30, 50, INK);
        fill(&mut wide, 130, 8, 150, 50, INK);
        assert_eq!(backdrop_subject(&wide, W, H), None);
    }

    #[test]
    fn transparent_pixels_count_as_background() {
        // 全透明：没有边缘像素可取底色。
        let mut clear = canvas(PINK);
        for p in clear.chunks_exact_mut(4) {
            p[3] = 0;
        }
        assert_eq!(backdrop_subject(&clear, W, H), None);

        // 主体旁边一块透明的「前景色」不计入。
        let mut px = canvas(PINK);
        fill(&mut px, 60, 8, 100, 50, INK);
        let expected = backdrop_subject(&px, W, H);
        fill(&mut px, 120, 8, 150, 50, INK);
        for y in 8..50 {
            for x in 120..150 {
                px[(y * W + x) * 4 + 3] = 0;
            }
        }
        assert_eq!(backdrop_subject(&px, W, H), expected);
    }

    #[test]
    fn tiny_images_have_no_subject() {
        assert_eq!(backdrop_subject(&[255u8; 7 * 10 * 4], 7, 10), None);
        assert_eq!(backdrop_subject(&[255u8; 20 * 3 * 4], 20, 3), None);
    }

    #[test]
    fn ffi_reports_found_flag_and_rejects_bad_buffers() {
        let mut px = canvas(PINK);
        fill(&mut px, 60, 8, 100, 50, INK);
        let mut out = [0f64; 3];
        let mut found = -1i32;
        let call = |px: &[u8], len: usize, w: u32, h: u32, out: &mut [f64; 3], found: &mut i32| unsafe {
            ffc_image_backdrop_subject(px.as_ptr(), len, w, h, out.as_mut_ptr(), found)
        };
        assert_eq!(
            call(&px, px.len(), W as u32, H as u32, &mut out, &mut found),
            status::OK
        );
        assert_eq!(found, 1);
        let s = backdrop_subject(&px, W, H).unwrap();
        assert_eq!(out, [s.center, s.start, s.end]);

        let flat = canvas(PINK);
        let mut untouched = [7f64; 3];
        assert_eq!(
            call(
                &flat,
                flat.len(),
                W as u32,
                H as u32,
                &mut untouched,
                &mut found
            ),
            status::OK
        );
        assert_eq!(found, 0);
        assert_eq!(untouched, [7f64; 3]);

        assert_eq!(
            call(&px, px.len() - 1, W as u32, H as u32, &mut out, &mut found),
            status::BUFFER_TOO_SMALL
        );
        assert_eq!(
            call(&px, px.len(), 0, H as u32, &mut out, &mut found),
            status::INVALID_ARGUMENT
        );
        assert_eq!(
            unsafe {
                ffc_image_backdrop_subject(
                    std::ptr::null(),
                    0,
                    W as u32,
                    H as u32,
                    out.as_mut_ptr(),
                    &mut found,
                )
            },
            status::NULL_ARGUMENT
        );
    }
}
