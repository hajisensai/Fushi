//! JPEG XL 静态图解码：`ffc_image_decode` / `ffc_image_probe` / `ffc_image_to_png` 认出文件头后走这里。
//!
//! 解码器是 `jxl-oxide`（纯 Rust、MIT OR Apache-2.0，五端交叉编译不要 C 工具链）。关掉默认的
//! `rayon`：导入本来就在后台 isolate 里一页一页转，不再为它养一个全局线程池。
//!
//! - 裸码流与 ISO BMFF 容器都认（[is_jxl]），只看文件头，不看扩展名；
//! - 码流里的方向由解码器应用好（JPEG XL 的方向是规范要求的显示变换，同 AVIF 的 `irot`，与
//!   `orient` 参数无关），[probe] 与 [decode] 的宽高一致；
//! - 动画只取第一个关键帧（漫画页没有动画语义，同多页 TIFF 只取首页）；
//! - 输出 8 位 sRGB（带 ICC 的经 moxcms 换算），灰度保持 1 / 2 通道，免得黑白漫画转 PNG 时体积
//!   白涨。换算不了的 CMYK 返回 BAD_INPUT：四通道对不上这里的灰度 / RGB(A) 出口。

use crate::status;
use jxl_oxide::{AllocTracker, EnumColourEncoding, InitializeResult, JxlImage, RenderingIntent};

type R<T> = Result<T, i32>;

/// 画布像素上限（同 AVIF）：防恶意文件头让我们分配几十 GB。
const MAX_PIXELS: u64 = 16384 * 16384;

/// 解码过程的内存上限：超过就当坏文件返回错误，不让进程被系统杀掉。
const MAX_ALLOC_BYTES: usize = 0x7fff_ffff;

/// 裸码流的文件头。
const CODESTREAM_SIGNATURE: &[u8] = &[0xff, 0x0a];
/// 容器格式的首个盒子（`JXL ` 签名盒）。
const CONTAINER_SIGNATURE: &[u8] = &[
    0, 0, 0, 0x0c, b'J', b'X', b'L', b' ', 0x0d, 0x0a, 0x87, 0x0a,
];

pub(super) fn is_jxl(data: &[u8]) -> bool {
    data.starts_with(CODESTREAM_SIGNATURE) || data.starts_with(CONTAINER_SIGNATURE)
}

/// 解出的像素：`(像素, 宽, 高, 通道数 1..=4)`，行紧排 uint8。
pub(super) fn decode(data: &[u8]) -> R<(Vec<u8>, u32, u32, u32)> {
    let mut image = open(data)?;
    // 首帧没装全（文件被截断）就不出图：半张页面比导入时报错更糟。
    if image.num_loaded_keyframes() == 0 {
        return Err(status::BAD_INPUT);
    }
    // 统一换成 sRGB（P3 / HDR / 带 ICC 的都在内）：落盘的 PNG 不带色彩描述，显示端一律按 sRGB 看。
    image.request_color_encoding(if image.pixel_format().is_grayscale() {
        EnumColourEncoding::gray_srgb(RenderingIntent::Relative)
    } else {
        EnumColourEncoding::srgb(RenderingIntent::Relative)
    });
    match render_first_frame(&image) {
        // ICC 坏了或色彩管理不支持它：退回原色彩空间的值，页面仍看得了。
        Err(_) if image.original_icc().is_some() => render_first_frame(&open(data)?),
        result => result,
    }
}

fn render_first_frame(image: &JxlImage) -> R<(Vec<u8>, u32, u32, u32)> {
    if image.pixel_format().has_black() {
        return Err(status::BAD_INPUT);
    }
    let render = image.render_frame(0).map_err(|_| status::BAD_INPUT)?;
    let mut stream = render.stream();
    let (w, h, channels) = (stream.width(), stream.height(), stream.channels());
    if w == 0 || h == 0 || !(1..=4).contains(&channels) {
        return Err(status::BAD_INPUT);
    }
    let mut pixels = vec![0u8; w as usize * h as usize * channels as usize];
    if stream.write_to_buffer(&mut pixels) != pixels.len() {
        return Err(status::BAD_INPUT);
    }
    Ok((pixels, w, h, channels))
}

/// 只读文件头的宽高（方向已应用）。
pub(super) fn probe(data: &[u8]) -> R<(u32, u32)> {
    let mut uninit = JxlImage::builder().build_uninit();
    // 逐段喂到文件头读完为止，不把整张码流搬进解码器。解码器可能只收下一部分（盒子头跨段），
    // 余下的下一轮重喂。
    let mut at = 0;
    while at < data.len() {
        let end = data.len().min(at + 4096);
        let fed = uninit
            .feed_bytes(&data[at..end])
            .map_err(|_| status::BAD_INPUT)?;
        if fed == 0 {
            break;
        }
        at += fed;
        match uninit.try_init().map_err(|_| status::BAD_INPUT)? {
            InitializeResult::NeedMoreData(next) => uninit = next,
            InitializeResult::Initialized(image) => return checked_size(&image),
        }
    }
    Err(status::BAD_INPUT)
}

fn open(data: &[u8]) -> R<JxlImage> {
    if !is_jxl(data) {
        return Err(status::BAD_INPUT);
    }
    probe(data)?;
    JxlImage::builder()
        .alloc_tracker(AllocTracker::with_limit(MAX_ALLOC_BYTES))
        .read(data)
        .map_err(|_| status::BAD_INPUT)
}

fn checked_size(image: &JxlImage) -> R<(u32, u32)> {
    let (w, h) = (image.width(), image.height());
    if w == 0 || h == 0 || w as u64 * h as u64 > MAX_PIXELS {
        return Err(status::BAD_INPUT);
    }
    Ok((w, h))
}

#[cfg(test)]
mod tests {
    use super::super::{FORMAT_JXL, decode_image, transcode_png};
    use super::*;

    // 夹具用 libjxl 的 `cjxl` 从已知像素编成（`-d 0` 无损、`-d 1` 有损），期望像素见各测试。
    const GRAY: &[u8] = include_bytes!("../../testdata/jxl/gray_lossless.jxl");
    const GRAY_ICC: &[u8] = include_bytes!("../../testdata/jxl/gray_icc_lossless.jxl");
    const RGB_LOSSY: &[u8] = include_bytes!("../../testdata/jxl/rgb_lossy_container.jxl");
    const RGBA: &[u8] = include_bytes!("../../testdata/jxl/rgba_lossless.jxl");
    const ANIMATION: &[u8] = include_bytes!("../../testdata/jxl/animation.jxl");

    fn png(data: &[u8]) -> image::DynamicImage {
        let bytes = transcode_png(data).unwrap();
        image::load_from_memory_with_format(&bytes, image::ImageFormat::Png).unwrap()
    }

    #[test]
    fn lossless_gray_stays_single_channel_and_exact() {
        let expected: Vec<u8> = (0..53u32)
            .flat_map(|y| (0..37u32).map(move |x| ((x * 7 + y) % 256) as u8))
            .collect();
        let out = png(GRAY);
        assert_eq!(out.color(), image::ColorType::L8);
        assert_eq!((out.width(), out.height()), (37, 53));
        assert_eq!(out.into_luma8().into_raw(), expected);
    }

    #[test]
    fn embedded_gray_profile_is_converted_to_srgb() {
        // 同一张图，带 gamma 2.2 的灰度 ICC（0x0233 = 2.199）：换成 sRGB 后仍是单通道，值按
        // 传递函数换算，不是原样抄出来的。
        let out = png(GRAY_ICC);
        assert_eq!(out.color(), image::ColorType::L8);
        let out = out.into_luma8();
        assert_eq!(out.dimensions(), (37, 53));
        for (x, y, p) in out.enumerate_pixels() {
            let linear = (f64::from((x * 7 + y) % 256) / 255.0).powf(0x0233 as f64 / 256.0);
            let srgb = if linear <= 0.0031308 {
                12.92 * linear
            } else {
                1.055 * linear.powf(1.0 / 2.4) - 0.055
            };
            let want = (srgb * 255.0).round() as i32;
            assert!(
                (i32::from(p[0]) - want).abs() <= 2,
                "({x},{y}) {} vs {want}",
                p[0]
            );
        }
    }

    #[test]
    fn lossless_alpha_is_kept() {
        let out = png(RGBA);
        assert_eq!(out.color(), image::ColorType::Rgba8);
        let out = out.into_rgba8();
        for (x, y, p) in out.enumerate_pixels() {
            // 全透明像素的颜色编码器可以丢，只比 alpha。
            assert_eq!(p[3], (x * 12) as u8);
            if x > 0 {
                assert_eq!(&p.0[..3], &[(x * 9) as u8, (y * 20) as u8, 77]);
            }
        }
    }

    #[test]
    fn lossy_container_is_close_to_the_source() {
        let out = png(RGB_LOSSY);
        assert_eq!(out.color(), image::ColorType::Rgb8);
        let out = out.into_rgb8();
        assert_eq!(out.dimensions(), (96, 64));
        for (x, y, p) in out.enumerate_pixels() {
            for (got, want) in p.0.iter().zip([x * 2, y * 3, 90]) {
                assert!(
                    (i32::from(*got) - want as i32).abs() <= 24,
                    "({x},{y}) {p:?}"
                );
            }
        }
    }

    #[test]
    fn animation_yields_its_first_frame() {
        let out = png(ANIMATION).into_rgb8();
        assert_eq!(out.dimensions(), (16, 16));
        assert!(out.pixels().all(|p| p.0 == [200, 0, 0]));
    }

    #[test]
    fn decode_expands_gray_and_probe_matches() {
        for data in [GRAY, GRAY_ICC, RGB_LOSSY, RGBA, ANIMATION] {
            let d = decode_image(data, true).unwrap();
            assert_eq!(d.format, FORMAT_JXL);
            assert_eq!(probe(data), Ok((d.width, d.height)));
            assert_eq!(d.pixels.len(), (d.width * d.height * d.channels) as usize);
            assert!(d.channels == 3 || d.channels == 4);
        }
    }

    #[test]
    fn damaged_files_are_rejected() {
        assert_eq!(transcode_png(&[0xff, 0x0a]), Err(status::BAD_INPUT));
        for data in [GRAY, RGB_LOSSY, RGBA] {
            // 截断到任何长度都不许崩，也不许把半张图当成功。
            for cut in 0..data.len() * 3 / 4 {
                assert!(transcode_png(&data[..cut]).is_err(), "cut at {cut}");
            }
            // 逐字节翻坏：结果随意，不许 panic。
            for at in 2..data.len() {
                let mut bad = data.to_vec();
                bad[at] ^= 0x5a;
                let _ = transcode_png(&bad);
            }
        }
    }

    /// 手动量体积与耗时：`JXL_BENCH_DIR=<放 .jxl 的目录>` 加 `--ignored --nocapture`。
    #[test]
    #[ignore]
    fn bench_png_against_lossless_webp() {
        use image::ImageEncoder;
        let dir = std::env::var("JXL_BENCH_DIR").unwrap();
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            let data = std::fs::read(&path).unwrap();
            let t = std::time::Instant::now();
            let (pixels, w, h, channels) = decode(&data).unwrap();
            let decoded = t.elapsed();
            let t = std::time::Instant::now();
            let png = super::super::encode_raw_png(&pixels, w, h, channels).unwrap();
            let png_time = t.elapsed();
            let color = match channels {
                1 => image::ExtendedColorType::L8,
                2 => image::ExtendedColorType::La8,
                3 => image::ExtendedColorType::Rgb8,
                _ => image::ExtendedColorType::Rgba8,
            };
            let t = std::time::Instant::now();
            let mut webp = Vec::new();
            image::codecs::webp::WebPEncoder::new_lossless(&mut webp)
                .write_image(&pixels, w, h, color)
                .unwrap();
            println!(
                "{} {w}x{h}x{channels} jxl={} decode={decoded:?} png={} {png_time:?} webp={} {:?}",
                path.file_name().unwrap().to_string_lossy(),
                data.len(),
                png.len(),
                webp.len(),
                t.elapsed()
            );
        }
    }
}
