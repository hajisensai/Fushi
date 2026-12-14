//! `ffc_image_seed_colors`：从一张缩小后的图里取主题种子色（封面卡 / 详情页 / 应用图标主题色 /
//! 页面背景图取色候选共用的唯一一份实现，拍板台 pr5177b-ask1）。
//!
//! 流程与 Material 的动态取色相同：Celebi 量化（Wu 直方图切分给初始簇 → Lab 空间加权 k-means）
//! 得到最多 [QUANTIZE_COLORS] 个颜色及其像素数，再由 Score 按「色相邻域占比 + CAM16 彩度」挑出
//! 最适合当种子的几个（彼此色相至少差 15°）。与 `ColorScheme.fromImageProvider` 的两点区别是
//! 本模块自己的口径：alpha 低于 [MIN_ALPHA] 的像素不参与（透明区的 RGB 是任意值）；整张图都是
//! 灰阶时不落到 Score 的谷歌蓝，而是关掉筛选取得分最高的那个灰。
//!
//! 量化与评分按 material_color_utilities 0.13.0（Apache-2.0，Dart）的 `quantizer_wu.dart`、
//! `quantizer_wsmeans.dart`、`score.dart`、`cam16.dart`、`viewing_conditions.dart`、`color_utils.dart`
//! 移植。原先 Dart 侧（`icon_seed_color.dart`）直接调那个包，现在运行时只有这一份。不追求与那个包
//! 逐位一致（维护者拍板：颜色接近、观感合理即可），两处与上游不同：
//! - WSMeans 在 Wu 给不满簇数时，从输入点里均匀取点补簇（上游用 `Random(0x42688)` 随机挑点）；
//! - WSMeans 的三角不等式剪枝按簇下标查簇间距离（上游把距离行排序后按排序位置当簇下标，剪错了簇）。
//!
//! 超越函数用 std 的 f64 方法，末位随平台可以不同；测试按「与原 Dart 实现的结果接近」断言，
//! 参照数据是 packages/fushi_compute/test/fixtures/seed_color_vectors.json（由
//! tool/gen_seed_color_vectors.dart 从原 Dart 实现生成）。

use std::collections::HashMap;
use std::sync::OnceLock;

use crate::{guard, status};

/// Celebi 量化的最大簇数（与 `ColorScheme.fromImageProvider` 一致）。
pub const QUANTIZE_COLORS: usize = 128;
/// 低于这个 alpha 的像素不参与取色。
pub const MIN_ALPHA: u8 = 128;
/// 一次最多要这么多个候选种子色（量化最多出 [QUANTIZE_COLORS] 个颜色，再多没有意义）。
pub const MAX_DESIRED: usize = QUANTIZE_COLORS;

// ───────────────────────────── 颜色空间（color_utils.dart） ─────────────────────────────

const SRGB_TO_XYZ: [[f64; 3]; 3] = [
    [0.41233895, 0.35762064, 0.18051042],
    [0.2126, 0.7152, 0.0722],
    [0.01932141, 0.11916382, 0.95034478],
];
const XYZ_TO_SRGB: [[f64; 3]; 3] = [
    [
        3.2413774792388685,
        -1.5376652402851851,
        -0.49885366846268053,
    ],
    [-0.9691452513005321, 1.8758853451067872, 0.04156585616912061],
    [
        0.05562093689691305,
        -0.20395524564742123,
        1.0571799111220335,
    ],
];
const WHITE_POINT_D65: [f64; 3] = [95.047, 100.0, 108.883];

fn argb_from_rgb(r: i64, g: i64, b: i64) -> u32 {
    0xFF00_0000 | (((r & 255) as u32) << 16) | (((g & 255) as u32) << 8) | ((b & 255) as u32)
}

fn red(argb: u32) -> u8 {
    (argb >> 16) as u8
}
fn green(argb: u32) -> u8 {
    (argb >> 8) as u8
}
fn blue(argb: u32) -> u8 {
    argb as u8
}

/// sRGB 通道（0..=255）→ 线性光（0..=100）。
fn linearized(component: u8) -> f64 {
    let normalized = component as f64 / 255.0;
    if normalized <= 0.040449936 {
        normalized / 12.92 * 100.0
    } else {
        f64::powf((normalized + 0.055) / 1.055, 2.4) * 100.0
    }
}

/// 线性光（0..=100）→ sRGB 通道。
fn delinearized(component: f64) -> i64 {
    let normalized = component / 100.0;
    let d = if normalized <= 0.0031308 {
        normalized * 12.92
    } else {
        1.055 * f64::powf(normalized, 1.0 / 2.4) - 0.055
    };
    // Dart `double.round()`：四舍五入、远离零，与 f64::round 相同。
    ((d * 255.0).round() as i64).clamp(0, 255)
}

fn lab_f(t: f64) -> f64 {
    let e = 216.0 / 24389.0;
    let kappa = 24389.0 / 27.0;
    if t > e {
        f64::powf(t, 1.0 / 3.0)
    } else {
        (kappa * t + 16.0) / 116.0
    }
}

fn lab_invf(ft: f64) -> f64 {
    let e = 216.0 / 24389.0;
    let kappa = 24389.0 / 27.0;
    let ft3 = ft * ft * ft;
    if ft3 > e {
        ft3
    } else {
        (116.0 * ft - 16.0) / kappa
    }
}

fn xyz_from_argb(argb: u32) -> [f64; 3] {
    let r = linearized(red(argb));
    let g = linearized(green(argb));
    let b = linearized(blue(argb));
    let m = &SRGB_TO_XYZ;
    [
        r * m[0][0] + g * m[0][1] + b * m[0][2],
        r * m[1][0] + g * m[1][1] + b * m[1][2],
        r * m[2][0] + g * m[2][1] + b * m[2][2],
    ]
}

fn lab_from_argb(argb: u32) -> [f64; 3] {
    let [x, y, z] = xyz_from_argb(argb);
    let fx = lab_f(x / WHITE_POINT_D65[0]);
    let fy = lab_f(y / WHITE_POINT_D65[1]);
    let fz = lab_f(z / WHITE_POINT_D65[2]);
    [116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz)]
}

fn argb_from_lab(lab: [f64; 3]) -> u32 {
    let fy = (lab[0] + 16.0) / 116.0;
    let fx = lab[1] / 500.0 + fy;
    let fz = fy - lab[2] / 200.0;
    let x = lab_invf(fx) * WHITE_POINT_D65[0];
    let y = lab_invf(fy) * WHITE_POINT_D65[1];
    let z = lab_invf(fz) * WHITE_POINT_D65[2];
    let m = &XYZ_TO_SRGB;
    let lr = m[0][0] * x + m[0][1] * y + m[0][2] * z;
    let lg = m[1][0] * x + m[1][1] * y + m[1][2] * z;
    let lb = m[2][0] * x + m[2][1] * y + m[2][2] * z;
    argb_from_rgb(delinearized(lr), delinearized(lg), delinearized(lb))
}

/// 两个 Lab 点的距离平方（CIE76 不开方，只用来比大小）。
fn lab_distance(a: [f64; 3], b: [f64; 3]) -> f64 {
    let dl = a[0] - b[0];
    let da = a[1] - b[1];
    let db = a[2] - b[2];
    dl * dl + da * da + db * db
}

// ───────────────────────────── CAM16 色相 / 彩度（cam16.dart） ─────────────────────────────

/// sRGB 默认观察条件下 CAM16 要用到的常量（`ViewingConditions.make()` 的默认参数）。
struct ViewingConditions {
    n: f64,
    aw: f64,
    nbb: f64,
    ncb: f64,
    c: f64,
    nc: f64,
    rgb_d: [f64; 3],
    fl: f64,
    z: f64,
}

fn viewing_conditions() -> &'static ViewingConditions {
    static VC: OnceLock<ViewingConditions> = OnceLock::new();
    VC.get_or_init(|| {
        let white = WHITE_POINT_D65;
        let y_from_lstar = |lstar: f64| 100.0 * lab_invf((lstar + 16.0) / 116.0);
        let adapting_luminance = 200.0 / std::f64::consts::PI * y_from_lstar(50.0) / 100.0;
        let background_lstar = 50.0f64;
        let surround = 2.0f64;
        let rw = white[0] * 0.401288 + white[1] * 0.650173 + white[2] * -0.051461;
        let gw = white[0] * -0.250268 + white[1] * 1.204414 + white[2] * 0.045854;
        let bw = white[0] * -0.002079 + white[1] * 0.048952 + white[2] * 0.953127;
        let f = 0.8 + surround / 10.0;
        let lerp = |start: f64, stop: f64, amount: f64| (1.0 - amount) * start + amount * stop;
        let c = if f >= 0.9 {
            lerp(0.59, 0.69, (f - 0.9) * 10.0)
        } else {
            lerp(0.525, 0.59, (f - 0.8) * 10.0)
        };
        let d = (f * (1.0 - (1.0 / 3.6) * f64::exp((-adapting_luminance - 42.0) / 92.0)))
            .clamp(0.0, 1.0);
        let rgb_d = [
            d * (100.0 / rw) + 1.0 - d,
            d * (100.0 / gw) + 1.0 - d,
            d * (100.0 / bw) + 1.0 - d,
        ];
        let k = 1.0 / (5.0 * adapting_luminance + 1.0);
        let k4 = k * k * k * k;
        let k4f = 1.0 - k4;
        let fl = k4 * adapting_luminance
            + 0.1 * k4f * k4f * f64::powf(5.0 * adapting_luminance, 1.0 / 3.0);
        let n = y_from_lstar(background_lstar) / white[1];
        let z = 1.48 + n.sqrt();
        let nbb = 0.725 / f64::powf(n, 0.2);
        let factors = [
            f64::powf(fl * rgb_d[0] * rw / 100.0, 0.42),
            f64::powf(fl * rgb_d[1] * gw / 100.0, 0.42),
            f64::powf(fl * rgb_d[2] * bw / 100.0, 0.42),
        ];
        let rgb_a = [
            400.0 * factors[0] / (factors[0] + 27.13),
            400.0 * factors[1] / (factors[1] + 27.13),
            400.0 * factors[2] / (factors[2] + 27.13),
        ];
        let aw = (40.0 * rgb_a[0] + 20.0 * rgb_a[1] + rgb_a[2]) / 20.0 * nbb;
        ViewingConditions {
            n,
            aw,
            nbb,
            ncb: nbb,
            c,
            nc: f,
            rgb_d,
            fl,
            z,
        }
    })
}

fn signum(v: f64) -> f64 {
    if v < 0.0 {
        -1.0
    } else if v == 0.0 {
        0.0
    } else {
        1.0
    }
}

/// CAM16 的色相（度，`[0, 360]`）与彩度。
fn cam16_hue_chroma(argb: u32) -> (f64, f64) {
    let vc = viewing_conditions();
    let [x, y, z] = xyz_from_argb(argb);
    let rc = 0.401288 * x + 0.650173 * y - 0.051461 * z;
    let gc = -0.250268 * x + 1.204414 * y + 0.045854 * z;
    let bc = -0.002079 * x + 0.048952 * y + 0.953127 * z;
    let rd = vc.rgb_d[0] * rc;
    let gd = vc.rgb_d[1] * gc;
    let bd = vc.rgb_d[2] * bc;
    let raf = f64::powf(vc.fl * rd.abs() / 100.0, 0.42);
    let gaf = f64::powf(vc.fl * gd.abs() / 100.0, 0.42);
    let baf = f64::powf(vc.fl * bd.abs() / 100.0, 0.42);
    let ra = signum(rd) * 400.0 * raf / (raf + 27.13);
    let ga = signum(gd) * 400.0 * gaf / (gaf + 27.13);
    let ba = signum(bd) * 400.0 * baf / (baf + 27.13);
    let a = (11.0 * ra + -12.0 * ga + ba) / 11.0;
    let b = (ra + ga - 2.0 * ba) / 9.0;
    let u = (20.0 * ra + 20.0 * ga + 21.0 * ba) / 20.0;
    let p2 = (40.0 * ra + 20.0 * ga + ba) / 20.0;
    let atan_degrees = f64::atan2(b, a) * 180.0 / std::f64::consts::PI;
    let hue = if atan_degrees < 0.0 {
        atan_degrees + 360.0
    } else if atan_degrees >= 360.0 {
        atan_degrees - 360.0
    } else {
        atan_degrees
    };
    let ac = p2 * vc.nbb;
    let j = 100.0 * f64::powf(ac / vc.aw, vc.c * vc.z);
    let hue_prime = if hue < 20.14 { hue + 360.0 } else { hue };
    let e_hue = (1.0 / 4.0) * (f64::cos(hue_prime * std::f64::consts::PI / 180.0 + 2.0) + 3.8);
    let p1 = 50000.0 / 13.0 * e_hue * vc.nc * vc.ncb;
    let t = p1 * (a * a + b * b).sqrt() / (u + 0.305);
    let alpha = f64::powf(t, 0.9) * f64::powf(1.64 - f64::powf(0.29, vc.n), 0.73);
    let chroma = alpha * (j / 100.0).sqrt();
    (hue, chroma)
}

// ───────────────────────────── Wu 量化（quantizer_wu.dart） ─────────────────────────────

const INDEX_BITS: usize = 5;
const MAX_INDEX: usize = 32;
const SIDE_LENGTH: usize = 33;
const TOTAL_SIZE: usize = 35937;

fn wu_index(r: usize, g: usize, b: usize) -> usize {
    (r << (INDEX_BITS * 2)) + (r << (INDEX_BITS + 1)) + (g << INDEX_BITS) + r + g + b
}

#[derive(Clone, Copy, Default)]
struct WuBox {
    r0: usize,
    r1: usize,
    g0: usize,
    g1: usize,
    b0: usize,
    b1: usize,
    vol: usize,
}

#[derive(Clone, Copy, PartialEq)]
enum Direction {
    Red,
    Green,
    Blue,
}

struct Wu {
    weights: Vec<i64>,
    moments_r: Vec<i64>,
    moments_g: Vec<i64>,
    moments_b: Vec<i64>,
    moments: Vec<f64>,
}

impl Wu {
    /// 直方图（每通道取高 5 位）并就地累成三维前缀和。
    fn new(colors: &[u32], counts: &[u64]) -> Self {
        let mut wu = Wu {
            weights: vec![0; TOTAL_SIZE],
            moments_r: vec![0; TOTAL_SIZE],
            moments_g: vec![0; TOTAL_SIZE],
            moments_b: vec![0; TOTAL_SIZE],
            moments: vec![0.0; TOTAL_SIZE],
        };
        let bits_to_remove = 8 - INDEX_BITS;
        for (&pixel, &count) in colors.iter().zip(counts) {
            let count = count as i64;
            let (r, g, b) = (red(pixel) as i64, green(pixel) as i64, blue(pixel) as i64);
            let index = wu_index(
                (r as usize >> bits_to_remove) + 1,
                (g as usize >> bits_to_remove) + 1,
                (b as usize >> bits_to_remove) + 1,
            );
            wu.weights[index] += count;
            wu.moments_r[index] += r * count;
            wu.moments_g[index] += g * count;
            wu.moments_b[index] += b * count;
            wu.moments[index] += (count * (r * r + g * g + b * b)) as f64;
        }
        for r in 1..SIDE_LENGTH {
            let mut area = [0i64; SIDE_LENGTH];
            let mut area_r = [0i64; SIDE_LENGTH];
            let mut area_g = [0i64; SIDE_LENGTH];
            let mut area_b = [0i64; SIDE_LENGTH];
            let mut area2 = [0f64; SIDE_LENGTH];
            for g in 1..SIDE_LENGTH {
                let (mut line, mut line_r, mut line_g, mut line_b) = (0i64, 0i64, 0i64, 0i64);
                let mut line2 = 0f64;
                for b in 1..SIDE_LENGTH {
                    let index = wu_index(r, g, b);
                    line += wu.weights[index];
                    line_r += wu.moments_r[index];
                    line_g += wu.moments_g[index];
                    line_b += wu.moments_b[index];
                    line2 += wu.moments[index];
                    area[b] += line;
                    area_r[b] += line_r;
                    area_g[b] += line_g;
                    area_b[b] += line_b;
                    area2[b] += line2;
                    let previous = wu_index(r - 1, g, b);
                    wu.weights[index] = wu.weights[previous] + area[b];
                    wu.moments_r[index] = wu.moments_r[previous] + area_r[b];
                    wu.moments_g[index] = wu.moments_g[previous] + area_g[b];
                    wu.moments_b[index] = wu.moments_b[previous] + area_b[b];
                    wu.moments[index] = wu.moments[previous] + area2[b];
                }
            }
        }
        wu
    }

    fn volume(cube: &WuBox, moment: &[i64]) -> i64 {
        moment[wu_index(cube.r1, cube.g1, cube.b1)]
            - moment[wu_index(cube.r1, cube.g1, cube.b0)]
            - moment[wu_index(cube.r1, cube.g0, cube.b1)]
            + moment[wu_index(cube.r1, cube.g0, cube.b0)]
            - moment[wu_index(cube.r0, cube.g1, cube.b1)]
            + moment[wu_index(cube.r0, cube.g1, cube.b0)]
            + moment[wu_index(cube.r0, cube.g0, cube.b1)]
            - moment[wu_index(cube.r0, cube.g0, cube.b0)]
    }

    fn bottom(cube: &WuBox, direction: Direction, moment: &[i64]) -> i64 {
        match direction {
            Direction::Red => {
                -moment[wu_index(cube.r0, cube.g1, cube.b1)]
                    + moment[wu_index(cube.r0, cube.g1, cube.b0)]
                    + moment[wu_index(cube.r0, cube.g0, cube.b1)]
                    - moment[wu_index(cube.r0, cube.g0, cube.b0)]
            }
            Direction::Green => {
                -moment[wu_index(cube.r1, cube.g0, cube.b1)]
                    + moment[wu_index(cube.r1, cube.g0, cube.b0)]
                    + moment[wu_index(cube.r0, cube.g0, cube.b1)]
                    - moment[wu_index(cube.r0, cube.g0, cube.b0)]
            }
            Direction::Blue => {
                -moment[wu_index(cube.r1, cube.g1, cube.b0)]
                    + moment[wu_index(cube.r1, cube.g0, cube.b0)]
                    + moment[wu_index(cube.r0, cube.g1, cube.b0)]
                    - moment[wu_index(cube.r0, cube.g0, cube.b0)]
            }
        }
    }

    fn top(cube: &WuBox, direction: Direction, position: usize, moment: &[i64]) -> i64 {
        match direction {
            Direction::Red => {
                moment[wu_index(position, cube.g1, cube.b1)]
                    - moment[wu_index(position, cube.g1, cube.b0)]
                    - moment[wu_index(position, cube.g0, cube.b1)]
                    + moment[wu_index(position, cube.g0, cube.b0)]
            }
            Direction::Green => {
                moment[wu_index(cube.r1, position, cube.b1)]
                    - moment[wu_index(cube.r1, position, cube.b0)]
                    - moment[wu_index(cube.r0, position, cube.b1)]
                    + moment[wu_index(cube.r0, position, cube.b0)]
            }
            Direction::Blue => {
                moment[wu_index(cube.r1, cube.g1, position)]
                    - moment[wu_index(cube.r1, cube.g0, position)]
                    - moment[wu_index(cube.r0, cube.g1, position)]
                    + moment[wu_index(cube.r0, cube.g0, position)]
            }
        }
    }

    fn variance(&self, cube: &WuBox) -> f64 {
        let dr = Self::volume(cube, &self.moments_r);
        let dg = Self::volume(cube, &self.moments_g);
        let db = Self::volume(cube, &self.moments_b);
        let m = &self.moments;
        let xx = m[wu_index(cube.r1, cube.g1, cube.b1)]
            - m[wu_index(cube.r1, cube.g1, cube.b0)]
            - m[wu_index(cube.r1, cube.g0, cube.b1)]
            + m[wu_index(cube.r1, cube.g0, cube.b0)]
            - m[wu_index(cube.r0, cube.g1, cube.b1)]
            + m[wu_index(cube.r0, cube.g1, cube.b0)]
            + m[wu_index(cube.r0, cube.g0, cube.b1)]
            - m[wu_index(cube.r0, cube.g0, cube.b0)];
        let hypotenuse = dr * dr + dg * dg + db * db;
        let volume = Self::volume(cube, &self.weights);
        xx - hypotenuse as f64 / volume as f64
    }

    /// 沿 `direction` 在 `[first, last)` 里找让两半「均值平方和」最大的切点；切不了返回 -1。
    #[allow(clippy::too_many_arguments)]
    fn maximize(
        &self,
        cube: &WuBox,
        direction: Direction,
        first: usize,
        last: usize,
        whole_r: i64,
        whole_g: i64,
        whole_b: i64,
        whole_w: i64,
    ) -> (isize, f64) {
        let bottom_r = Self::bottom(cube, direction, &self.moments_r);
        let bottom_g = Self::bottom(cube, direction, &self.moments_g);
        let bottom_b = Self::bottom(cube, direction, &self.moments_b);
        let bottom_w = Self::bottom(cube, direction, &self.weights);
        let mut max = 0.0f64;
        let mut cut = -1isize;
        for i in first..last {
            let mut half_r = bottom_r + Self::top(cube, direction, i, &self.moments_r);
            let mut half_g = bottom_g + Self::top(cube, direction, i, &self.moments_g);
            let mut half_b = bottom_b + Self::top(cube, direction, i, &self.moments_b);
            let mut half_w = bottom_w + Self::top(cube, direction, i, &self.weights);
            if half_w == 0 {
                continue;
            }
            let mut temp =
                (half_r * half_r + half_g * half_g + half_b * half_b) as f64 / half_w as f64;
            half_r = whole_r - half_r;
            half_g = whole_g - half_g;
            half_b = whole_b - half_b;
            half_w = whole_w - half_w;
            if half_w == 0 {
                continue;
            }
            temp += (half_r * half_r + half_g * half_g + half_b * half_b) as f64 / half_w as f64;
            if temp > max {
                max = temp;
                cut = i as isize;
            }
        }
        (cut, max)
    }

    /// 把 `one` 一分为二（另一半写进 `two`）；切不了返回 false，两个盒子都不动。
    fn cut(&self, one: &mut WuBox, two: &mut WuBox) -> bool {
        let whole_r = Self::volume(one, &self.moments_r);
        let whole_g = Self::volume(one, &self.moments_g);
        let whole_b = Self::volume(one, &self.moments_b);
        let whole_w = Self::volume(one, &self.weights);
        let (cut_r, max_r) = self.maximize(
            one,
            Direction::Red,
            one.r0 + 1,
            one.r1,
            whole_r,
            whole_g,
            whole_b,
            whole_w,
        );
        let (cut_g, max_g) = self.maximize(
            one,
            Direction::Green,
            one.g0 + 1,
            one.g1,
            whole_r,
            whole_g,
            whole_b,
            whole_w,
        );
        let (cut_b, max_b) = self.maximize(
            one,
            Direction::Blue,
            one.b0 + 1,
            one.b1,
            whole_r,
            whole_g,
            whole_b,
            whole_w,
        );
        let direction = if max_r >= max_g && max_r >= max_b {
            if cut_r < 0 {
                return false;
            }
            Direction::Red
        } else if max_g >= max_r && max_g >= max_b {
            Direction::Green
        } else {
            Direction::Blue
        };
        two.r1 = one.r1;
        two.g1 = one.g1;
        two.b1 = one.b1;
        // 走到绿 / 蓝分支时对应的 max 严格大于 0，切点一定有效（>= 1）。
        match direction {
            Direction::Red => {
                one.r1 = cut_r as usize;
                two.r0 = one.r1;
                two.g0 = one.g0;
                two.b0 = one.b0;
            }
            Direction::Green => {
                one.g1 = cut_g as usize;
                two.r0 = one.r0;
                two.g0 = one.g1;
                two.b0 = one.b0;
            }
            Direction::Blue => {
                one.b1 = cut_b as usize;
                two.r0 = one.r0;
                two.g0 = one.g0;
                two.b0 = one.b1;
            }
        }
        one.vol = (one.r1 - one.r0) * (one.g1 - one.g0) * (one.b1 - one.b0);
        two.vol = (two.r1 - two.r0) * (two.g1 - two.g0) * (two.b1 - two.b0);
        true
    }

    /// 反复切方差最大的盒子，直到 `max_colors` 个或再也切不动；返回各盒子的均值色。
    fn colors(&self, max_colors: usize) -> Vec<u32> {
        let mut cubes = vec![WuBox::default(); max_colors];
        cubes[0] = WuBox {
            r1: MAX_INDEX,
            g1: MAX_INDEX,
            b1: MAX_INDEX,
            ..WuBox::default()
        };
        let mut volume_variance = vec![0.0f64; max_colors];
        let mut next = 0usize;
        let mut generated = max_colors;
        let mut i = 1usize;
        while i < max_colors {
            let (mut one, mut two) = (cubes[next], cubes[i]);
            if self.cut(&mut one, &mut two) {
                cubes[next] = one;
                cubes[i] = two;
                volume_variance[next] = if one.vol > 1 {
                    self.variance(&one)
                } else {
                    0.0
                };
                volume_variance[i] = if two.vol > 1 {
                    self.variance(&two)
                } else {
                    0.0
                };
            } else {
                volume_variance[next] = 0.0;
                i -= 1;
            }
            next = 0;
            let mut temp = volume_variance[0];
            for (j, &v) in volume_variance.iter().enumerate().take(i + 1).skip(1) {
                if v > temp {
                    temp = v;
                    next = j;
                }
            }
            if temp <= 0.0 {
                generated = i + 1;
                break;
            }
            i += 1;
        }
        let mut colors = Vec::with_capacity(generated);
        for cube in &cubes[..generated] {
            let weight = Self::volume(cube, &self.weights);
            if weight > 0 {
                let mean = |moment: &[i64]| -> i64 {
                    (Self::volume(cube, moment) as f64 / weight as f64).round() as i64
                };
                colors.push(argb_from_rgb(
                    mean(&self.moments_r),
                    mean(&self.moments_g),
                    mean(&self.moments_b),
                ));
            }
        }
        colors
    }
}

// ───────────────────────────── WSMeans（quantizer_wsmeans.dart） ─────────────────────────────

const WSMEANS_MAX_ITERATIONS: usize = 5;

/// 去重后的不透明像素：`colors` 按首次出现的顺序，`counts` 是各自的像素数。
struct Histogram {
    colors: Vec<u32>,
    counts: Vec<u64>,
}

impl Histogram {
    fn from_rgba(rgba: &[u8]) -> Self {
        let mut index: HashMap<u32, usize> = HashMap::new();
        let mut colors: Vec<u32> = Vec::new();
        let mut counts: Vec<u64> = Vec::new();
        for p in rgba.chunks_exact(4) {
            if p[3] < MIN_ALPHA {
                continue;
            }
            let argb = argb_from_rgb(p[0] as i64, p[1] as i64, p[2] as i64);
            let slot = *index.entry(argb).or_insert_with(|| {
                colors.push(argb);
                counts.push(0);
                colors.len() - 1
            });
            counts[slot] += 1;
        }
        Histogram { colors, counts }
    }
}

/// Lab 空间加权 k-means，初始簇取 `starting`（Wu 的结果），不够 `min(max_colors, 颜色数)` 个时
/// 从输入点里均匀取点补。返回 `(argb, 像素数)`，顺序 = 簇下标顺序（空簇与重复色跳过）。
fn wsmeans(histogram: &Histogram, max_colors: usize, starting: &[u32]) -> Vec<(u32, u64)> {
    let points: Vec<[f64; 3]> = histogram.colors.iter().map(|&c| lab_from_argb(c)).collect();
    let counts = &histogram.counts;
    let point_count = points.len();
    let cluster_count = max_colors.min(point_count);
    if cluster_count == 0 {
        return Vec::new();
    }
    let mut clusters: Vec<[f64; 3]> = starting.iter().map(|&c| lab_from_argb(c)).collect();
    if cluster_count > clusters.len() {
        // k-means 只要起点互不相同、铺得开；按下标等距取（`additional <= point_count`，下标严格
        // 递增不重复），结果可复现，不需要随机数。
        let additional = cluster_count - clusters.len();
        clusters.extend((0..additional).map(|k| points[k * point_count / additional]));
    }
    let mut cluster_indices: Vec<usize> = (0..point_count).map(|i| i % cluster_count).collect();
    // 簇间距离平方（对角线恒 0），给下面的三角不等式剪枝用。
    let mut distances = vec![0.0f64; cluster_count * cluster_count];
    let mut pixel_count_sums = vec![0u64; cluster_count];
    for iteration in 0..WSMEANS_MAX_ITERATIONS {
        let mut points_moved = 0usize;
        for i in 0..cluster_count {
            for j in i + 1..cluster_count {
                let distance = lab_distance(clusters[i], clusters[j]);
                distances[j * cluster_count + i] = distance;
                distances[i * cluster_count + j] = distance;
            }
        }
        for i in 0..point_count {
            let point = points[i];
            let previous_index = cluster_indices[i];
            let previous_distance = lab_distance(point, clusters[previous_index]);
            let mut minimum_distance = previous_distance;
            let mut new_index: Option<usize> = None;
            let row =
                &distances[previous_index * cluster_count..(previous_index + 1) * cluster_count];
            for (j, &row_distance) in row.iter().enumerate() {
                // |c_prev c_j| >= 2·|p c_prev| 时 |p c_j| >= |p c_prev|（三角不等式；这里都是平方），
                // 这个簇不可能更近，不必算。
                if row_distance >= 4.0 * previous_distance {
                    continue;
                }
                let distance = lab_distance(point, clusters[j]);
                if distance < minimum_distance {
                    minimum_distance = distance;
                    new_index = Some(j);
                }
            }
            if let Some(j) = new_index {
                points_moved += 1;
                cluster_indices[i] = j;
            }
        }
        if points_moved == 0 && iteration > 0 {
            break;
        }
        let mut sums = vec![[0.0f64; 3]; cluster_count];
        pixel_count_sums.fill(0);
        for i in 0..point_count {
            let cluster = cluster_indices[i];
            let count = counts[i];
            pixel_count_sums[cluster] += count;
            sums[cluster][0] += points[i][0] * count as f64;
            sums[cluster][1] += points[i][1] * count as f64;
            sums[cluster][2] += points[i][2] * count as f64;
        }
        for i in 0..cluster_count {
            let count = pixel_count_sums[i];
            clusters[i] = if count == 0 {
                [0.0, 0.0, 0.0]
            } else {
                [
                    sums[i][0] / count as f64,
                    sums[i][1] / count as f64,
                    sums[i][2] / count as f64,
                ]
            };
        }
    }
    let mut out: Vec<(u32, u64)> = Vec::with_capacity(cluster_count);
    for i in 0..cluster_count {
        let count = pixel_count_sums[i];
        if count == 0 {
            continue;
        }
        let argb = argb_from_lab(clusters[i]);
        if out.iter().any(|&(c, _)| c == argb) {
            continue;
        }
        out.push((argb, count));
    }
    out
}

/// Celebi 量化：Wu 给初始簇，WSMeans 收敛。
fn quantize(histogram: &Histogram) -> Vec<(u32, u64)> {
    if histogram.colors.is_empty() {
        return Vec::new();
    }
    let starting = Wu::new(&histogram.colors, &histogram.counts).colors(QUANTIZE_COLORS);
    wsmeans(histogram, QUANTIZE_COLORS, &starting)
}

// ───────────────────────────── Score（score.dart） ─────────────────────────────

const TARGET_CHROMA: f64 = 48.0;
const WEIGHT_PROPORTION: f64 = 0.7;
const WEIGHT_CHROMA_ABOVE: f64 = 0.3;
const WEIGHT_CHROMA_BELOW: f64 = 0.1;
const CUTOFF_CHROMA: f64 = 5.0;
const CUTOFF_EXCITED_PROPORTION: f64 = 0.01;

fn difference_degrees(a: f64, b: f64) -> f64 {
    180.0 - ((a - b).abs() - 180.0).abs()
}

/// 按「色相邻域（±15°）像素占比 + 彩度」给量化结果打分，挑最多 `desired` 个彼此色相错开的颜色。
/// `filter` 为真时先筛掉彩度不到 5 或邻域占比不到 1% 的。一个都挑不出返回空表（上游在这里塞
/// 谷歌蓝兜底，本模块的调用方改成取灰，见 [seed_colors]）。
fn score(quantized: &[(u32, u64)], desired: usize, filter: bool) -> Vec<u32> {
    struct Scored {
        argb: u32,
        hue: f64,
        score: f64,
    }
    let hcts: Vec<(u32, f64, f64)> = quantized
        .iter()
        .map(|&(argb, _)| {
            let (hue, chroma) = cam16_hue_chroma(argb);
            (argb, hue, chroma)
        })
        .collect();
    let mut hue_population = [0u64; 360];
    let mut population_sum = 0u64;
    for (&(_, population), &(_, hue, _)) in quantized.iter().zip(&hcts) {
        // 色相理论上可以正好舍入到 360.0（上游会越界抛错）；这里并进 0°。
        hue_population[hue.floor() as usize % 360] += population;
        population_sum += population;
    }
    let mut hue_excited = [0.0f64; 360];
    for hue in 0..360i32 {
        let proportion = hue_population[hue as usize] as f64 / population_sum as f64;
        for i in hue - 14..hue + 16 {
            hue_excited[i.rem_euclid(360) as usize] += proportion;
        }
    }
    let mut scored: Vec<Scored> = Vec::with_capacity(hcts.len());
    for &(argb, hue, chroma) in &hcts {
        let proportion = hue_excited[(hue.round() as i64).rem_euclid(360) as usize];
        if filter && (chroma < CUTOFF_CHROMA || proportion <= CUTOFF_EXCITED_PROPORTION) {
            continue;
        }
        let proportion_score = proportion * 100.0 * WEIGHT_PROPORTION;
        let chroma_weight = if chroma < TARGET_CHROMA {
            WEIGHT_CHROMA_BELOW
        } else {
            WEIGHT_CHROMA_ABOVE
        };
        scored.push(Scored {
            argb,
            hue,
            score: proportion_score + (chroma - TARGET_CHROMA) * chroma_weight,
        });
    }
    // 分数高的在前。稳定排序：分数完全相等时保持量化结果的顺序。
    scored.sort_by(|a, b| b.score.total_cmp(&a.score));
    let mut chosen: Vec<&Scored> = Vec::new();
    for difference in (15..=90).rev() {
        chosen.clear();
        for entry in &scored {
            let duplicate = chosen
                .iter()
                .any(|c| difference_degrees(entry.hue, c.hue) < difference as f64);
            if !duplicate {
                chosen.push(entry);
            }
            if chosen.len() >= desired {
                break;
            }
        }
        if chosen.len() >= desired {
            break;
        }
    }
    chosen.iter().map(|c| c.argb).collect()
}

/// 非预乘 RGBA8888 像素（每像素 4 字节，尾部不足 4 字节的忽略）→ 最多 `desired` 个候选种子色
/// （ARGB，alpha 恒 0xFF，按适合程度排序）。
///
/// 有彩色时是 Score 筛选后的结果（彼此色相错开）；整张图都是灰阶（筛选后一个不剩）时返回一个
/// 元素：关掉筛选后得分最高的那个灰。没有可用像素（全透明 / 空输入）或 `desired == 0` 返回空表。
pub fn seed_colors(rgba: &[u8], desired: usize) -> Vec<u32> {
    if desired == 0 {
        return Vec::new();
    }
    let quantized = quantize(&Histogram::from_rgba(rgba));
    if quantized.is_empty() {
        return Vec::new();
    }
    let scored = score(&quantized, desired, true);
    if !scored.is_empty() {
        return scored;
    }
    // 不筛选时每个量化色都有分数，量化结果非空就一定挑得出一个。
    score(&quantized, 1, false)
}

/// 非预乘 RGBA8888（每像素 4 字节，不要求行列信息）→ 候选种子色，见 [seed_colors]。
///
/// `out` 写入 `*out_count` 个 ARGB（`0 <= *out_count <= desired`）。`*out_count == 0` 表示没有
/// 可用像素（全透明 / `len < 4`），是结论不是失败，返回 [status::OK]。`desired` 不在
/// `1..=MAX_DESIRED`（128）返回 [status::INVALID_ARGUMENT]。
///
/// 112×112 的图实测约 8～18 ms（颜色越杂越慢，上界是每个像素都不同色），调用方放后台 isolate。
///
/// # Safety
/// `rgba` 按 `len` 可读（`len == 0` 时可为空）；`out` 可写 `desired` 个 u32；`out_count` 可写一个 u32。
#[no_mangle]
pub unsafe extern "C" fn ffc_image_seed_colors(
    rgba: *const u8,
    len: usize,
    desired: u32,
    out: *mut u32,
    out_count: *mut u32,
) -> i32 {
    guard(|| {
        if out.is_null() || out_count.is_null() || (rgba.is_null() && len != 0) {
            return status::NULL_ARGUMENT;
        }
        let desired = desired as usize;
        if desired == 0 || desired > MAX_DESIRED {
            return status::INVALID_ARGUMENT;
        }
        let pixels: &[u8] = if len == 0 {
            &[]
        } else {
            std::slice::from_raw_parts(rgba, len)
        };
        let colors = seed_colors(pixels, desired);
        for (i, &argb) in colors.iter().enumerate() {
            out.add(i).write_unaligned(argb);
        }
        out_count.write_unaligned(colors.len() as u32);
        status::OK
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> serde_json::Value {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../packages/fushi_compute/test/fixtures/seed_color_vectors.json");
        let raw = std::fs::read_to_string(&path).expect("seed colour fixture is readable");
        serde_json::from_str(&raw).expect("fixture is JSON")
    }

    fn u32s(v: &serde_json::Value) -> Vec<u32> {
        v.as_array()
            .expect("array")
            .iter()
            .map(|x| x.as_u64().expect("u32") as u32)
            .collect()
    }

    /// xorshift32：与 tool/gen_seed_color_vectors.dart 的 `_Rng` 逐行对应。
    struct Rng(u32);

    impl Rng {
        fn new(seed: u32) -> Self {
            Rng(if seed == 0 { 0x9E37_79B9 } else { seed })
        }
        fn next(&mut self) -> u32 {
            let mut x = self.0;
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            self.0 = x;
            x
        }
        fn below(&mut self, n: u32) -> u32 {
            self.next() % n
        }
    }

    fn jitter(rng: &mut Rng, v: u32, amount: u32) -> u8 {
        if amount == 0 {
            return v as u8;
        }
        (v as i64 + rng.below(2 * amount + 1) as i64 - amount as i64).clamp(0, 255) as u8
    }

    fn rgb(c: u32) -> (u32, u32, u32) {
        ((c >> 16) & 255, (c >> 8) & 255, c & 255)
    }

    /// 与 tool/gen_seed_color_vectors.dart 的 `genImage` 逐行对应（随机数的取用顺序必须一致）。
    fn gen_image(kind: u32, w: usize, h: usize, seed: u32, p0: u32, p1: u32) -> Vec<u8> {
        let mut rng = Rng::new(seed);
        let mut out = vec![0u8; w * h * 4];
        let put = |out: &mut Vec<u8>, i: usize, r: u8, g: u8, b: u8, a: u8| {
            out[i * 4..i * 4 + 4].copy_from_slice(&[r, g, b, a]);
        };
        match kind {
            0 => {
                let (r, g, b) = rgb(rng.next());
                for i in 0..w * h {
                    put(&mut out, i, r as u8, g as u8, b as u8, 255);
                }
            }
            1 => {
                for i in 0..w * h {
                    let (r, g, b) = rgb(rng.next());
                    put(&mut out, i, r as u8, g as u8, b as u8, 255);
                }
            }
            2 | 7 => {
                let palette: Vec<u32> = (0..p0).map(|_| rng.next() & 0xFF_FFFF).collect();
                for i in 0..w * h {
                    let (r, g, b) = rgb(palette[rng.below(p0) as usize]);
                    let r = jitter(&mut rng, r, p1);
                    let g = jitter(&mut rng, g, p1);
                    let b = jitter(&mut rng, b, p1);
                    let a = if kind == 7 { rng.below(256) as u8 } else { 255 };
                    put(&mut out, i, r, g, b, a);
                }
            }
            3 => {
                for y in 0..h {
                    for x in 0..w {
                        let r = if w > 1 { x * 255 / (w - 1) } else { 0 };
                        let g = if h > 1 { y * 255 / (h - 1) } else { 0 };
                        let b = jitter(&mut rng, p0, p1);
                        put(&mut out, y * w + x, r as u8, g as u8, b, 255);
                    }
                }
            }
            4 => {
                let bg = rng.next() & 0xFF_FFFF;
                let mut canvas = vec![bg; w * h];
                for _ in 0..p0 {
                    let c = rng.next() & 0xFF_FFFF;
                    let x0 = rng.below(w as u32) as usize;
                    let y0 = rng.below(h as u32) as usize;
                    let x1 = x0 + 1 + rng.below((w - x0) as u32) as usize;
                    let y1 = y0 + 1 + rng.below((h - y0) as u32) as usize;
                    for y in y0..y1 {
                        for x in x0..x1 {
                            canvas[y * w + x] = c;
                        }
                    }
                }
                for (i, &c) in canvas.iter().enumerate() {
                    let (r, g, b) = rgb(c);
                    let r = jitter(&mut rng, r, p1);
                    let g = jitter(&mut rng, g, p1);
                    let b = jitter(&mut rng, b, p1);
                    put(&mut out, i, r, g, b, 255);
                }
            }
            5 => {
                let levels: Vec<u32> = (0..p0).map(|_| rng.below(256)).collect();
                for i in 0..w * h {
                    let level = levels[rng.below(p0) as usize];
                    let v = jitter(&mut rng, level, p1);
                    put(&mut out, i, v, v, v, 255);
                }
            }
            6 => {
                let body = rgb(rng.next() & 0xFF_FFFF);
                let ring = rgb(rng.next() & 0xFF_FFFF);
                let (cx2, cy2) = (w as i64, h as i64);
                let rad2 = w.min(h) as i64;
                let outer = rad2 * rad2;
                let inner = (rad2 * 3 / 4) * (rad2 * 3 / 4);
                let edge = (rad2 + 2 * p0 as i64) * (rad2 + 2 * p0 as i64);
                for y in 0..h {
                    for x in 0..w {
                        let dx = 2 * x as i64 + 1 - cx2;
                        let dy = 2 * y as i64 + 1 - cy2;
                        let d2 = dx * dx + dy * dy;
                        let i = y * w + x;
                        if d2 <= inner || d2 <= outer {
                            let c = if d2 <= inner { body } else { ring };
                            let r = jitter(&mut rng, c.0, p1);
                            let g = jitter(&mut rng, c.1, p1);
                            let b = jitter(&mut rng, c.2, p1);
                            put(&mut out, i, r, g, b, 255);
                        } else if d2 <= edge {
                            let a = rng.below(256) as u8;
                            put(&mut out, i, ring.0 as u8, ring.1 as u8, ring.2 as u8, a);
                        } else {
                            let (r, g, b) = rgb(rng.next());
                            put(&mut out, i, r as u8, g as u8, b as u8, 0);
                        }
                    }
                }
            }
            _ => panic!("unknown kind {kind}"),
        }
        out
    }

    /// 向量里没有生成参数的那一张：所有像素 alpha 都低于门槛。
    fn all_transparent(w: usize, h: usize) -> Vec<u8> {
        let mut out = vec![0u8; w * h * 4];
        for i in 0..w * h {
            out[i * 4] = 255;
            out[i * 4 + 3] = (i % MIN_ALPHA as usize) as u8;
        }
        out
    }

    fn image_of(vector: &serde_json::Value) -> Vec<u8> {
        match vector.get("spec") {
            Some(spec) => {
                let s = u32s(spec);
                gen_image(s[0], s[1] as usize, s[2] as usize, s[3], s[4], s[5])
            }
            None => {
                assert_eq!(vector["name"], "all_transparent_8x8");
                all_transparent(8, 8)
            }
        }
    }

    #[test]
    fn cam16_and_lab_match_the_reference() {
        let fixture = fixture();
        let cases = fixture["hct"].as_array().expect("hct cases");
        assert!(cases.len() >= 60);
        for case in cases {
            let argb = case["argb"].as_u64().expect("argb") as u32;
            let (hue, chroma) = cam16_hue_chroma(argb);
            let want_hue = case["hue"].as_f64().expect("hue");
            let want_chroma = case["chroma"].as_f64().expect("chroma");
            assert!(
                (hue - want_hue).abs() < 1e-9,
                "{argb:08x} hue {hue} vs {want_hue}"
            );
            assert!(
                (chroma - want_chroma).abs() < 1e-9,
                "{argb:08x} chroma {chroma} vs {want_chroma}"
            );
            let lab = lab_from_argb(argb);
            for (k, want) in case["lab"].as_array().expect("lab").iter().enumerate() {
                let want = want.as_f64().expect("lab component");
                assert!(
                    (lab[k] - want).abs() < 1e-9,
                    "{argb:08x} lab[{k}] {} vs {want}",
                    lab[k]
                );
            }
            // Lab 往返回到原色（量化结果就是这么从簇中心变回 ARGB 的）。
            assert_eq!(argb_from_lab(lab), argb, "{argb:08x} lab round trip");
        }
    }

    /// 两个颜色的 Lab 距离（CIE76 ΔE）。
    fn delta_e(a: u32, b: u32) -> f64 {
        lab_distance(lab_from_argb(a), lab_from_argb(b)).sqrt()
    }

    /// 冻结向量：49 张程序生成的图上，种子色与 1 / 4 / 8 个候选和原 Dart 实现（material_color_utilities
    /// 0.13.0）的结果接近，不要求逐位一致。实测 49 张里约 20 张种子色与参照相同，ΔE 最大约 21（色块图上
    /// 同一色相族的另一块），CAM16 色相差最大约 10°。
    #[test]
    fn frozen_vectors_stay_close_to_the_dart_reference() {
        let fixture = fixture();
        let images = fixture["images"].as_array().expect("images");
        assert!(images.len() >= 49, "fixture lost vectors: {}", images.len());
        let hue_of = |argb: u32| cam16_hue_chroma(argb).0;
        let chroma_of = |argb: u32| cam16_hue_chroma(argb).1;
        for vector in images {
            let name = vector["name"].as_str().expect("name");
            let rgba = image_of(vector);
            let want_seed = vector["seed"].as_u64().map(|v| v as u32);
            let got_seed = seed_colors(&rgba, 1).first().copied();
            match (want_seed, got_seed) {
                (None, None) => {}
                (Some(want), Some(got)) if chroma_of(want) < CUTOFF_CHROMA => {
                    assert!(
                        chroma_of(got) < CUTOFF_CHROMA,
                        "{name}: gray {want:08x} became {got:08x}"
                    );
                    assert!(
                        delta_e(want, got) <= 2.0,
                        "{name}: gray {want:08x} vs {got:08x}"
                    );
                }
                (Some(want), Some(got)) => {
                    // 同一色相族：Score 自己认为相差不到 15° 的两个颜色是「同一种颜色」。
                    let d = difference_degrees(hue_of(want), hue_of(got));
                    assert!(
                        d < 15.0,
                        "{name}: seed {want:08x} vs {got:08x}, {d:.1}° apart"
                    );
                }
                (want, got) => panic!("{name}: seed {want:?} vs {got:?}"),
            }
            // 候选列表的头一个就是种子色；后面几个在颜色很杂的图上本来就是一堆分数相近的
            // 颜色里挑的，不和参照逐个比，只要求和参照一样「有 / 没有」、不超过要的个数。
            for desired in [1usize, 4, 8] {
                let want = u32s(&vector["candidates"][desired.to_string()]);
                let got = seed_colors(&rgba, desired);
                assert_eq!(
                    got.is_empty(),
                    want.is_empty(),
                    "{name} candidates({desired})"
                );
                assert!(got.len() <= desired, "{name} candidates({desired})");
                assert_eq!(
                    got.first().copied(),
                    got_seed,
                    "{name} candidates({desired}) head"
                );
            }
        }
    }

    fn solid(argb: u32, pixels: usize) -> Vec<u8> {
        let (r, g, b) = rgb(argb);
        let mut out = Vec::with_capacity(pixels * 4);
        for _ in 0..pixels {
            out.extend_from_slice(&[r as u8, g as u8, b as u8, (argb >> 24) as u8]);
        }
        out
    }

    #[test]
    fn transparent_pixels_do_not_take_part() {
        // 透明底的 RGB 是任意值（这里填满鲜蓝），只有不透明的红是真实图标。
        let mut rgba = solid(0x001565C0, 900);
        rgba.extend(solid(0xFFC62828, 100));
        let seed = seed_colors(&rgba, 1);
        assert_eq!(seed, vec![0xFFC62828]);
        // alpha 正好在门槛上的算数，低一档的不算。
        assert_eq!(seed_colors(&solid(0x80C62828, 4), 1), vec![0xFFC62828]);
        assert!(seed_colors(&solid(0x7FC62828, 4), 1).is_empty());
    }

    #[test]
    fn grayscale_image_yields_a_gray_seed_not_google_blue() {
        let mut rgba = solid(0xFF404040, 256);
        rgba.extend(solid(0xFFE0E0E0, 768));
        for desired in [1usize, 4] {
            let seeds = seed_colors(&rgba, desired);
            assert_eq!(seeds.len(), 1, "gray image has one candidate");
            let (r, g, b) = rgb(seeds[0]);
            assert!(r == g && g == b, "seed {:08x} is not gray", seeds[0]);
            assert!(cam16_hue_chroma(seeds[0]).1 < 5.0);
        }
    }

    #[test]
    fn candidates_are_distinct_hues_in_score_order() {
        let mut rgba = solid(0xFFC62828, 400);
        rgba.extend(solid(0xFF2E7D32, 300));
        rgba.extend(solid(0xFF1565C0, 200));
        let seeds = seed_colors(&rgba, 8);
        assert_eq!(seeds.len(), 3);
        assert_eq!(seed_colors(&rgba, 1), vec![seeds[0]]);
        assert_eq!(seed_colors(&rgba, 2), seeds[..2].to_vec());
        for (i, &a) in seeds.iter().enumerate() {
            for &b in &seeds[i + 1..] {
                let d = difference_degrees(cam16_hue_chroma(a).0, cam16_hue_chroma(b).0);
                assert!(d >= 15.0, "{a:08x} / {b:08x} only {d}° apart");
            }
        }
    }

    #[test]
    fn empty_and_ragged_input() {
        assert!(seed_colors(&[], 4).is_empty());
        assert!(seed_colors(&[1, 2, 3], 4).is_empty());
        assert!(seed_colors(&solid(0xFF2E7D32, 4), 0).is_empty());
        // 尾部不足 4 字节的忽略。
        let mut rgba = solid(0xFF2E7D32, 4);
        rgba.extend_from_slice(&[9, 9, 9]);
        assert_eq!(seed_colors(&rgba, 1), vec![0xFF2E7D32]);
    }

    #[test]
    fn ffi_writes_candidates_and_validates_arguments() {
        let mut rgba = solid(0xFFC62828, 400);
        rgba.extend(solid(0xFF2E7D32, 300));
        let mut out = [0u32; 8];
        let mut count = 99u32;
        unsafe {
            assert_eq!(
                ffc_image_seed_colors(rgba.as_ptr(), rgba.len(), 8, out.as_mut_ptr(), &mut count),
                status::OK
            );
            assert_eq!(count, 2);
            assert_eq!(out[..2].to_vec(), seed_colors(&rgba, 8));
            assert_eq!(out[2..], [0u32; 6]);

            // 没有可用像素是结论，不是失败。
            let clear = solid(0x00FF0000, 16);
            count = 99;
            assert_eq!(
                ffc_image_seed_colors(clear.as_ptr(), clear.len(), 1, out.as_mut_ptr(), &mut count),
                status::OK
            );
            assert_eq!(count, 0);
            count = 99;
            assert_eq!(
                ffc_image_seed_colors(std::ptr::null(), 0, 1, out.as_mut_ptr(), &mut count),
                status::OK
            );
            assert_eq!(count, 0);

            for desired in [0u32, MAX_DESIRED as u32 + 1] {
                assert_eq!(
                    ffc_image_seed_colors(
                        rgba.as_ptr(),
                        rgba.len(),
                        desired,
                        out.as_mut_ptr(),
                        &mut count
                    ),
                    status::INVALID_ARGUMENT
                );
            }
            assert_eq!(
                ffc_image_seed_colors(std::ptr::null(), 4, 1, out.as_mut_ptr(), &mut count),
                status::NULL_ARGUMENT
            );
            assert_eq!(
                ffc_image_seed_colors(
                    rgba.as_ptr(),
                    rgba.len(),
                    1,
                    std::ptr::null_mut(),
                    &mut count
                ),
                status::NULL_ARGUMENT
            );
            assert_eq!(
                ffc_image_seed_colors(
                    rgba.as_ptr(),
                    rgba.len(),
                    1,
                    out.as_mut_ptr(),
                    std::ptr::null_mut()
                ),
                status::NULL_ARGUMENT
            );
        }
    }
}
