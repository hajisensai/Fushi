import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi/src/media/video/windows_hwdec_capability.dart';
import 'package:fushi_engine/media/video/bluray/bluray_source.dart'
    show decodeEdlSources;
import 'package:media_kit/media_kit.dart';

/// 视频播放的 mpv 配置（全局偏好），成体系覆盖解码/画质/画面几何/色彩均衡/音频/播放，
/// 外加原始 mpv.conf 逃生口。
///
/// 经 media_kit 底层 libmpv 的 `setProperty` 应用——与着色器同一边界
/// （见 [applyShadersToPlayer]）。**仅桌面 libmpv 实测可用**；非 libmpv 后端 / 不可
/// 运行时设置的属性（如 `vo`、`profile`）静默 no-op，[rawConf] 是高级逃生口
/// （写得进就生效，写不进就忽略，不报错不黑屏）。
///
/// **不含**：字幕轨/字幕大小/字幕延迟（已由字幕源菜单 + 字幕外观 + A/V 延迟覆盖）、
/// Anime4k（着色器对话框）、SVP/RIFE 帧插值（需外部工具链，非纯 libmpv 属性）。
@immutable
class VideoMpvConfig {
  static const int _schemaVersion = 2;

  const VideoMpvConfig({
    required this.hwdec,
    required this.highQuality,
    required this.deband,
    required this.dither,
    required this.interpolation,
    required this.deinterlace,
    required this.sigmoidUpscaling,
    required this.correctDownscaling,
    required this.videoRotate,
    required this.videoZoom,
    required this.aspectOverride,
    required this.panscan,
    required this.brightness,
    required this.contrast,
    required this.saturation,
    required this.gamma,
    required this.hue,
    required this.audioDelayMs,
    required this.audioPitchCorrection,
    required this.audioChannels,
    required this.normalizeDownmix,
    required this.audioPassthrough,
    required this.loopFile,
    required this.hdrToneMapping,
    required this.hdrComputePeak,
    required this.rawConf,
    this.volumeMax = kVideoVolumeMaxDefault,
  });

  /// 默认配置启用保守的内置高画质缩放；硬件解码默认交给 mpv 安全自动探测。
  static const VideoMpvConfig defaults = VideoMpvConfig(
    hwdec: 'auto-safe',
    highQuality: true,
    deband: false,
    dither: false,
    interpolation: false,
    deinterlace: false,
    sigmoidUpscaling: false,
    correctDownscaling: false,
    videoRotate: 0,
    videoZoom: 0,
    aspectOverride: '-1',
    panscan: 0,
    brightness: 0,
    contrast: 0,
    saturation: 0,
    gamma: 0,
    hue: 0,
    audioDelayMs: 0,
    audioPitchCorrection: true,
    audioChannels: 'auto-safe',
    normalizeDownmix: false,
    audioPassthrough: false,
    loopFile: false,
    hdrToneMapping: 'auto',
    hdrComputePeak: 'auto',
    rawConf: '',
  );

  /// 硬件解码：`no` | `auto-safe` | `auto-copy`。
  final String hwdec;

  /// 高画质渲染：on → 高质量 scale 链（桌面 `ewa_lanczossharp`；移动端回落轻量 `spline36`，
  /// 见 [resolveScaleProperties]，TODO-1196 修 realme8 HEVC 闪烁）；off → bilinear（mpv 默认）。
  final bool highQuality;

  /// 去色带 deband。
  final bool deband;

  /// 抖动：on → `dither-depth=auto`。
  final bool dither;

  /// 运动插帧（平滑流畅度）：on → interpolation + video-sync=display-resample + tscale。
  final bool interpolation;

  /// 去隔行 deinterlace（隔行片源用）。
  final bool deinterlace;

  /// S 形曲线上采样（减少振铃；mpv 默认 yes，本 app 默认 no——性能占用偏大，用户可开）。
  final bool sigmoidUpscaling;

  /// 线性光降采样（更准的缩小；mpv 默认 no）。
  final bool correctDownscaling;

  /// 画面旋转（度）：0/90/180/270。
  final int videoRotate;

  /// 画面缩放（log2，-2..2，0=原始）。
  final double videoZoom;

  /// 画面比例覆盖：`-1`(原始) | `16:9` | `4:3` | `2.35:1` | `1:1`。
  final String aspectOverride;

  /// 平移裁切 panscan（0..1，0=完整画面，1=填满裁切黑边）。
  final double panscan;

  /// 色彩均衡（-100..100，0=默认）。
  final int brightness;
  final int contrast;
  final int saturation;
  final int gamma;
  final int hue;

  /// 音频延迟（毫秒，正=音频滞后）→ `audio-delay` 秒。与字幕 A/V 延迟（_delayMs，
  /// 调字幕 cue 时序）正交：本项移真实音频轨。
  final int audioDelayMs;

  /// 音频变速保持音高（mpv 默认 yes）。
  final bool audioPitchCorrection;

  /// 声道布局：`auto-safe` | `stereo`（5.1 下混双声道）| `mono`。
  final String audioChannels;

  /// 下混时做响度归一化（mpv 默认 no）。
  final bool normalizeDownmix;

  /// 杜比 / DTS 码流直通（mpv `audio-spdif`，见 [kAudioPassthroughCodecs]）。
  ///
  /// **默认关，且不做「自动」**：mpv 无从得知 HDMI / 光纤另一头的功放能不能解这些
  /// 码流——系统音频端点照样报「支持多声道」，猜错的代价是无声或满屏噪音。关着时
  /// mpv 自己解码成多声道 PCM，任何设备都出声，5.1 / 7.1 照样环绕（见
  /// [resolveAudioChannels]）；只有想让功放亮 Atmos / DTS:X 灯的用户才需要打开。
  final bool audioPassthrough;

  /// 单文件循环。
  final bool loopFile;

  /// 音量上限（百分比，mpv `volume-max`）：取值见 [kVideoVolumeMaxValues]，默认 100
  /// = 不放大。调到 150 / 200 后音量滑条、滚轮、音量键与竖滑手势都能把音量推过
  /// 100%，超出部分由 mpv 软件增益放大（响度不足的片源用；过高会削波失真）。
  final int volumeMax;

  /// HDR→SDR 的色调映射曲线（mpv `tone-mapping`）。
  ///
  /// **这是 HDR 片源在 SDR 屏幕上的观感开关，不是 HDR 直通。** 本仓 Windows 侧走
  /// `vo=libmpv` render API → ANGLE → Flutter 外部纹理，共享纹理格式写死
  /// `DXGI_FORMAT_B8G8R8A8_UNORM`（8-bit SDR，见 third_party/media_kit_video 的
  /// angle_surface_manager.cc），10-bit PQ 根本出不去；Android 侧还额外有
  /// `vf=format=yuv420p` 的强制降位（Mali 16-bit 纹理 OOM，BUG-465）。所以能做的是
  /// **把不可避免的那次 HDR→SDR 映射做好**，而不是假装支持直通。
  ///
  /// 值域取 mpv 的合法名：`auto` | `bt.2390` | `bt.2446a` | `spline` | `reinhard`
  /// | `mobius` | `hable` | `clip`。只在真的需要色调映射时才起作用，SDR 片源不受影响。
  ///
  /// **软渲回落时本项无效**（同 `glsl-shaders` / `scale`）：ANGLE 初始化失败会让
  /// `video_output.cc` 退到 `MPV_RENDER_API_TYPE_SW`，那条路没有 vo=gpu 管线，
  /// 这两个属性和超分一样静默失效。用户报「HDR 开关没反应」时，第一步先看日志里
  /// 有没有那句 `S/W rendering ... are INERT`。
  final String hdrToneMapping;

  /// 逐帧动态峰值检测（mpv `hdr-compute-peak`）：`auto` | `yes` | `no`。
  ///
  /// 相信片源元数据里的 MaxCLL 常常过亮或过暗；打开后由 GPU 实测每帧峰值。代价是
  /// 一点 GPU 占用，弱机可以关掉。
  final String hdrComputePeak;

  /// 原始 mpv.conf 文本（每行 `key=value` 或裸 flag）；优先级高于上面结构化项。
  final String rawConf;

  VideoMpvConfig copyWith({
    String? hwdec,
    bool? highQuality,
    bool? deband,
    bool? dither,
    bool? interpolation,
    bool? deinterlace,
    bool? sigmoidUpscaling,
    bool? correctDownscaling,
    int? videoRotate,
    double? videoZoom,
    String? aspectOverride,
    double? panscan,
    int? brightness,
    int? contrast,
    int? saturation,
    int? gamma,
    int? hue,
    int? audioDelayMs,
    bool? audioPitchCorrection,
    String? audioChannels,
    bool? normalizeDownmix,
    bool? audioPassthrough,
    bool? loopFile,
    String? hdrToneMapping,
    String? hdrComputePeak,
    String? rawConf,
    int? volumeMax,
  }) => VideoMpvConfig(
    hwdec: hwdec ?? this.hwdec,
    highQuality: highQuality ?? this.highQuality,
    deband: deband ?? this.deband,
    dither: dither ?? this.dither,
    interpolation: interpolation ?? this.interpolation,
    deinterlace: deinterlace ?? this.deinterlace,
    sigmoidUpscaling: sigmoidUpscaling ?? this.sigmoidUpscaling,
    correctDownscaling: correctDownscaling ?? this.correctDownscaling,
    videoRotate: videoRotate ?? this.videoRotate,
    videoZoom: videoZoom ?? this.videoZoom,
    aspectOverride: aspectOverride ?? this.aspectOverride,
    panscan: panscan ?? this.panscan,
    brightness: brightness ?? this.brightness,
    contrast: contrast ?? this.contrast,
    saturation: saturation ?? this.saturation,
    gamma: gamma ?? this.gamma,
    hue: hue ?? this.hue,
    audioDelayMs: audioDelayMs ?? this.audioDelayMs,
    audioPitchCorrection: audioPitchCorrection ?? this.audioPitchCorrection,
    audioChannels: audioChannels ?? this.audioChannels,
    normalizeDownmix: normalizeDownmix ?? this.normalizeDownmix,
    audioPassthrough: audioPassthrough ?? this.audioPassthrough,
    loopFile: loopFile ?? this.loopFile,
    hdrToneMapping: hdrToneMapping ?? this.hdrToneMapping,
    hdrComputePeak: hdrComputePeak ?? this.hdrComputePeak,
    rawConf: rawConf ?? this.rawConf,
    volumeMax: volumeMax ?? this.volumeMax,
  );

  static String encode(VideoMpvConfig c) => jsonEncode(<String, dynamic>{
    '_v': _schemaVersion,
    'hwdec': c.hwdec,
    'highQuality': c.highQuality,
    'deband': c.deband,
    'dither': c.dither,
    'interpolation': c.interpolation,
    'deinterlace': c.deinterlace,
    'sigmoidUpscaling': c.sigmoidUpscaling,
    'correctDownscaling': c.correctDownscaling,
    'videoRotate': c.videoRotate,
    'videoZoom': c.videoZoom,
    'aspectOverride': c.aspectOverride,
    'panscan': c.panscan,
    'brightness': c.brightness,
    'contrast': c.contrast,
    'saturation': c.saturation,
    'gamma': c.gamma,
    'hue': c.hue,
    'audioDelayMs': c.audioDelayMs,
    'audioPitchCorrection': c.audioPitchCorrection,
    'audioChannels': c.audioChannels,
    'normalizeDownmix': c.normalizeDownmix,
    'audioPassthrough': c.audioPassthrough,
    'loopFile': c.loopFile,
    'hdrToneMapping': c.hdrToneMapping,
    'hdrComputePeak': c.hdrComputePeak,
    'rawConf': c.rawConf,
    'volumeMax': c.volumeMax,
  });

  static VideoMpvConfig decode(String? json) {
    if (json == null || json.isEmpty) return defaults;
    try {
      final dynamic d = jsonDecode(json);
      if (d is! Map) return defaults;
      final int version = d['_v'] is num ? (d['_v'] as num).toInt() : 1;
      int clampInt(Object? v, int fb, int lo, int hi) =>
          (v is num ? v.toInt() : fb).clamp(lo, hi);
      const Set<int> rotates = <int>{0, 90, 180, 270};
      const Set<String> hwdecs = <String>{'no', 'auto-safe', 'auto-copy'};
      const Set<String> channels = <String>{'auto-safe', 'stereo', 'mono'};
      final int rot = d['videoRotate'] is num
          ? (d['videoRotate'] as num).toInt()
          : 0;
      final String hw = d['hwdec'] is String
          ? d['hwdec'] as String
          : defaults.hwdec;
      String decodedHwdec = hwdecs.contains(hw) ? hw : defaults.hwdec;
      if (version < _schemaVersion && decodedHwdec == 'no') {
        decodedHwdec = defaults.hwdec;
      }
      final String ch = d['audioChannels'] is String
          ? d['audioChannels'] as String
          : 'auto-safe';
      // 值域白名单：坏值一律退回 auto。往 mpv 灌一个不认识的 tone-mapping 名不会
      // 崩，但会让整条属性下发**静默失败**，用户看到的是「开关没用」。
      final String tone = d['hdrToneMapping'] is String
          ? d['hdrToneMapping'] as String
          : defaults.hdrToneMapping;
      final String peak = d['hdrComputePeak'] is String
          ? d['hdrComputePeak'] as String
          : defaults.hdrComputePeak;
      return VideoMpvConfig(
        hwdec: decodedHwdec,
        highQuality: d['highQuality'] is bool
            ? d['highQuality'] as bool
            : defaults.highQuality,
        deband: d['deband'] == true,
        dither: d['dither'] == true,
        interpolation: d['interpolation'] == true,
        deinterlace: d['deinterlace'] == true,
        sigmoidUpscaling: d['sigmoidUpscaling'] == true, // 默认 false（性能占用）
        correctDownscaling: d['correctDownscaling'] == true,
        videoRotate: rotates.contains(rot) ? rot : 0,
        videoZoom:
            (d['videoZoom'] is num ? (d['videoZoom'] as num).toDouble() : 0.0)
                .clamp(-2.0, 2.0),
        aspectOverride: d['aspectOverride'] is String
            ? d['aspectOverride'] as String
            : '-1',
        panscan: (d['panscan'] is num ? (d['panscan'] as num).toDouble() : 0.0)
            .clamp(0.0, 1.0),
        brightness: clampInt(d['brightness'], 0, -100, 100),
        contrast: clampInt(d['contrast'], 0, -100, 100),
        saturation: clampInt(d['saturation'], 0, -100, 100),
        gamma: clampInt(d['gamma'], 0, -100, 100),
        hue: clampInt(d['hue'], 0, -100, 100),
        audioDelayMs: clampInt(d['audioDelayMs'], 0, -60000, 60000),
        audioPitchCorrection: d['audioPitchCorrection'] != false, // 默认 true
        audioChannels: channels.contains(ch) ? ch : 'auto-safe',
        normalizeDownmix: d['normalizeDownmix'] == true,
        audioPassthrough: d['audioPassthrough'] == true, // 默认 false
        loopFile: d['loopFile'] == true,
        hdrToneMapping: kHdrToneMappingValues.contains(tone)
            ? tone
            : defaults.hdrToneMapping,
        hdrComputePeak: kHdrComputePeakValues.contains(peak)
            ? peak
            : defaults.hdrComputePeak,
        rawConf: d['rawConf'] is String ? d['rawConf'] as String : '',
        volumeMax: kVideoVolumeMaxValues.contains(d['volumeMax'])
            ? d['volumeMax'] as int
            : kVideoVolumeMaxDefault,
      );
    } catch (_) {
      return defaults;
    }
  }
}

/// 视频音量上限的默认值（百分比）：不放大。
const int kVideoVolumeMaxDefault = 100;

/// [VideoMpvConfig.volumeMax] 的合法取值（百分比）。mpv `volume-max` 下限就是 100。
const List<int> kVideoVolumeMaxValues = <int>[100, 150, 200];

/// 各档上限里最高的一档：用户想要的音量（不随当前上限变）的取值上界。
const double kVideoVolumeMaxCeiling = 200;

/// 把存盘 / 传入的音量收进 0..[kVideoVolumeMaxCeiling]。当前配置的上限由播放器另外收，
/// 不在存取时收——那会把上限当成用户的选择存回去。
double clampVideoVolumeToCeiling(double volume) =>
    volume.clamp(0.0, kVideoVolumeMaxCeiling).toDouble();

/// mpv `tone-mapping` 的合法取值（本 app 暴露的子集）。
const Set<String> kHdrToneMappingValues = <String>{
  'auto',
  'bt.2390',
  'bt.2446a',
  'spline',
  'reinhard',
  'mobius',
  'hable',
  'clip',
};

/// mpv `hdr-compute-peak` 的取值。
const Set<String> kHdrComputePeakValues = <String>{'auto', 'yes', 'no'};

/// 解析 mpv.conf 风格文本为 `属性名→值` map。纯函数。
///
/// 规则：忽略空行与 `#` 注释行；`key=value` 去首尾空白并剥外层引号；裸 `key`（无 `=`）
/// 当作 `key=yes`（mpv flag 语义）。重复 key 后者覆盖。
Map<String, String> parseMpvConf(String text) {
  final Map<String, String> out = <String, String>{};
  for (final String rawLine in text.split('\n')) {
    final String line = rawLine.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    final int eq = line.indexOf('=');
    if (eq < 0) {
      out[line] = 'yes';
      continue;
    }
    final String key = line.substring(0, eq).trim();
    if (key.isEmpty) continue;
    String value = line.substring(eq + 1).trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1);
    }
    out[key] = value;
  }
  return out;
}

/// 把 [config] 构建成要 setProperty 的 `属性名→值` map。纯函数。
///
/// **全量 emit**（含中性默认值）：保证设置面板关掉某项时能在运行时复位回 mpv 默认，
/// 而非残留。默认配置下所有值等于 mpv 默认 → 视觉等价于「什么都没设」。raw 最后合并、
/// 同 key 覆盖结构化项。
/// 把 [hwdec] 偏好按平台解析成「实际下发给 libmpv 的 `hwdec` 值」。纯函数。
///
/// **根治 realme 8 / Android 11「视频闪烁 + 无画面」（BUG-465）。** media_kit 在 Android
/// 用的是**纹理渲染**路径——`AndroidVideoController` 强制 `vo=gpu` + `gpu-context=android`
/// + `opengl-es=yes`（见 media_kit_video `android_video_controller/real.dart`），libmpv 把
/// 解码帧画进 GL 纹理交给 Flutter 合成，**不存在**给硬件解码器直渲的 Android Surface /
/// native_window。
///
/// 而 libmpv 的 `auto-safe`（与裸 `auto`）在 Android 上会选 **surface-直渲** 的
/// `mediacodec` 硬解：它需要一个 `native_window` 把帧直接渲染上去。texture 路径没有这个
/// surface → HEVC 等走 `mediacodec` 时报 `hevc_mediacodec: Both surface and native_window
/// are NULL`，解码出不了帧 → 画面闪烁 / 全黑。
///
/// 与 texture/gpu 渲染**匹配**的硬解是 **copy 变体**（`mediacodec-copy`）：硬件解码后把帧
/// **拷回内存**再上传 GL 纹理，不需要任何 surface/native_window。`auto-copy` 即「自动挑一个
/// copy-back 硬解」，正好消除 surface-null。
///
/// 故 Android 上把会落到 surface-直渲的 `auto-safe` / `auto` 一律改写成 `auto-copy`；
/// `no`（软解）与 `auto-copy`（已是 copy）原样透传。这是**对齐 media_kit 的纹理渲染模型**
/// 的根因修复，对**所有** Android 设备一致（都走同一 texture 渲染器），不是给 realme 8
/// 打特例。
///
/// **根治 Windows + NVIDIA 起播整进程闪退（BUG-1639；BUG-1545 的未尽根因）。**
/// 同一条「渲染模型 ↔ 硬解后端必须匹配」的推理在 Windows 桌面端同样成立，只是失配的
/// 那一端换成了 CUDA：media_kit 的 `NativeVideoController` 在 Windows 也走**纹理渲染**
/// （libmpv render API + ANGLE/OpenGL）。BUG-1639 当时 ANGLE 用的是自己建的隐藏 D3D11
/// device，`d3d11va`（需 D3D11 interop）在 hwdec 探测里失败；而 mpv 的 `auto-safe` 白名单
/// 里**紧跟其后的就是 `nvdec`——它是 CUDA API 的封装**，于是 NVIDIA 机器上必然回退到它：
/// `Loading hwdec driver 'cuda'` → `cuInit()` / `cuCtxCreate_v2()` → `nvcuda64.dll` 内部
/// 空指针解引用 → 整个进程 `0xC0000005` 闪退（本机 minidump 四份栈完全一致，详见
/// `docs/bugs/BUG-1639-*.md`）。
///
/// BUG-1545 当时只把 media_kit 抢跑下发的裸 `auto` 换成了用户策略 `auto-safe`，**但
/// `auto-safe` 通往的是同一个 CUDA 后端**，故崩溃复发。真正的修复是让 Windows 下发的
/// hwdec 由 app 显式给出候选表，而不是继续在「哪个 auto」之间挑：
/// - `auto-safe` → [kWindowsAutoHwdec]（`d3d11va,d3d11va-copy`）：先走零拷贝 interop，失败
///   静默回落 copy-back；显卡确认能硬解 H.264 High 10 时末尾再加 `nvdec-copy`（见下）；
/// - `auto-copy` → [kWindowsCopyHwdec]（`d3d11va-copy`）：用户显式要 copy-back，只给 copy
///   变体；它同时是 BUG-1639 文档写给用户的「不碰 CUDA」缓解档，**任何显卡上都不含 CUDA 系
///   后端**（也不像裸 `auto-copy` 那样在无 d3d11va 的机器上落到 `cuda-copy`）；
/// - `no`（软解）原样透传。
///
/// `d3d11va` 是 Windows 8+ 的通用硬解（Intel / AMD / NVIDIA 全支持），两档都失败时
/// libmpv 自行回落软解，不会无画面。本机实测（`hwdec=d3d11va,d3d11va-copy` +
/// GL 上下文 + 本次崩溃的 10-bit HEVC 片源）：`Using hardware decoding (d3d11va-copy)`，
/// 全程不加载 `nvcuda64.dll`。
///
/// **零拷贝 `nvdec` 永不下发。** 在 media_kit 真实用的 ANGLE 上下文下实测：`nvdec` 的零拷贝
/// CUDA interop 会被 **mpv 自己拒绝**（`cuGLGetDevices` 失败 → `CUDA hwdec only works with
/// OpenGL or Vulkan backends`），因为 ANGLE 是 GLES-over-D3D11、不是 NVIDIA 的真 OpenGL。
/// 也就是说它只会在回落之前先跑一趟 `cuInit()` / `cuCtxCreate_v2()`——而那趟在本机 app
/// 进程里会栽进驱动空指针。
///
/// 零拷贝走的是 `d3d11va` 的 `d3d11-egl` interop：BUG-1644 让 ANGLE 绑定 media_kit 自建的
/// D3D11 device、并升级了 libmpv 后已打通（`video_output.cc` 打印
/// `libmpv d3d11-egl zero-copy interop: available`，BUG-3296 的真 app 探针在这条路径上取证），
/// 所以 `d3d11va` 排第一是默认首选，`d3d11va-copy` 只在 interop 不成立时兜底。
///
/// **D3D11VA 解不了的格式，只在显卡确认支持时交给 NVDEC copy-back（BUG-3315）。** D3D11VA
/// 的解码配置表里没有 H.264 High 10（Hi10P，番剧压制常见），`d3d11va` / `d3d11va-copy` 对它
/// 一律失败、回落 CPU 软解——画质无差别，但 1080p 的 10-bit H.264 整条解码压在 CPU 上，忙时
/// 就掉帧。NVDEC 从 Blackwell（RTX 50）起才支持 H.264 High 10，libmpv 能把它接进来的唯一
/// 路径是 CUDA 的 copy 变体 `nvdec-copy`。但 CUDA 初始化就是 BUG-1639 的崩溃现场（根因未
/// 追清），RTX 20/30/40 上它对 Hi10P 只会「初始化 CUDA → profile 不支持 → 回落软解」，
/// 白走一趟雷区、毫无收益。所以：
/// - 只有 [nvdecHigh10Capable]（默认取 [windowsNvdecHigh10Capable]，由
///   [installWindowsHwdecCapability] 在启动时按 DXGI 显卡身份判定）为真时，`auto-safe` 才用
///   [kWindowsAutoHwdecWithNvdec]；判定失败 / 未判定 / 非 Blackwell 一律不下发（保守）；
/// - `nvdec-copy` 排在全部 D3D11 候选**之后**：D3D11 能解的格式（H.264 8-bit、HEVC
///   Main/Main 10、VP9、AV1……）在前两档就成功，`nvcuda64.dll` 连加载都不会发生——BUG-1639
///   的 HEVC Main 10 片源在新列表下实测仍是 `d3d11va-copy`；
/// - `auto-copy` 恒不含 CUDA 系后端（见上）。
/// 本机 libmpv 实测（RTX 5090 / 驱动 596.49 / H.264 High 10 1080p）：列表
/// `d3d11va,d3d11va-copy,nvdec-copy` → `Using hardware decoding (nvdec-copy)`，输出 p010；
/// 14 个实例并发起播 ×5 轮无异常（BUG-1639 崩溃 dump 里并存 14 个 libmpv 实例）。只有这一台
/// 机器实测过，其它 Blackwell 型号与驱动版本是验证缺口（见 `docs/bugs/BUG-3315-*.md`）。
///
/// 非 Android / 非 Windows（macOS / Linux / iOS）原样透传，零行为变化。
///
/// [isAndroid] / [isWindows] 默认取 `Platform.isAndroid` / `Platform.isWindows`，
/// [nvdecHigh10Capable] 默认取启动时装配的 [windowsNvdecHigh10Capable]；注入仅为单测。
String resolvePlatformHwdec(
  String hwdec, {
  bool? isAndroid,
  bool? isWindows,
  bool? nvdecHigh10Capable,
}) {
  final bool android = isAndroid ?? Platform.isAndroid;
  if (android) {
    // Android 纹理渲染下，surface-直渲的 auto-safe/auto 会 surface-null，统一改 copy 变体。
    if (hwdec == 'auto-safe' || hwdec == 'auto') return 'auto-copy';
    return hwdec; // no（软解）/ auto-copy（已 copy）/ 其它显式值透传。
  }
  final bool windows = isWindows ?? Platform.isWindows;
  if (windows) {
    // Windows GL 纹理渲染下，裸 auto* 会在 d3d11va 之后直接选零拷贝 nvdec(CUDA)（BUG-1639）。
    // 显式给候选列表：D3D11 在前；CUDA 只以 copy 变体、只在显卡确认能硬解 H.264 High 10
    // 时排在最后兜底（BUG-3315）。auto-copy 是不碰 CUDA 的缓解档。
    if (hwdec == 'no') return 'no';
    if (hwdec == 'auto-copy') return kWindowsCopyHwdec;
    final bool nvdec = nvdecHigh10Capable ?? windowsNvdecHigh10Capable;
    // auto-safe / auto / 其它 auto 变体。
    return nvdec ? kWindowsAutoHwdecWithNvdec : kWindowsAutoHwdec;
  }
  return hwdec;
}

/// Windows 下 `auto-safe`（默认档）实际下发的 hwdec 候选列表（显卡未确认支持 NVDEC
/// H.264 High 10 时）。
///
/// 先 `d3d11va`（零拷贝 `d3d11-egl` interop，BUG-1644 打通后是默认首选）再
/// `d3d11va-copy`（copy-back，interop 不成立时兜底）。不含任何 CUDA 系后端。
/// 见 [resolvePlatformHwdec] 的 BUG-1639 / BUG-3315 说明。
const String kWindowsAutoHwdec = 'd3d11va,d3d11va-copy';

/// Windows 下 `auto-safe` 在显卡确认能用 NVDEC 硬解 H.264 High 10 时下发的候选列表：
/// [kWindowsAutoHwdec] 末尾加 `nvdec-copy`，只兜底 D3D11 没有解码配置的格式（H.264
/// High 10）。见 [resolvePlatformHwdec] 的 BUG-3315 说明。
const String kWindowsAutoHwdecWithNvdec = '$kWindowsAutoHwdec,nvdec-copy';

/// Windows 下 `auto-copy`（用户显式要 copy-back）实际下发的 hwdec 值。
///
/// 只给 copy 变体。它是 BUG-1639 文档写给用户的「不碰 CUDA」缓解档：**不得加入任何
/// CUDA 系后端**（`nvdec` / `cuda` 及其 copy 变体），无论显卡是否支持——加了就让用户手里
/// 唯一能绕开 `nvcuda64.dll` 初始化的档位失效。见 [resolvePlatformHwdec]。
const String kWindowsCopyHwdec = 'd3d11va-copy';

/// 把 [highQuality] 偏好按平台解析成「实际下发给 libmpv 的 scale 缩放链」属性 map。纯函数。
///
/// **根治 realme 8 / 移动中端 GPU「HEVC 视频闪烁」（TODO-1196；用户 BUG-465 亲测方向）。**
/// [highQuality] 开时桌面下发 `scale/cscale=ewa_lanczossharp`——EWA polar（径向）多抽头缩放
/// 画质最好，但每帧 GPU 开销极重。移动中端 GPU（realme 8 的 Mali 等）+ media_kit 纹理管线
/// （`vo=gpu` / `gpu-context=android` / `opengl-es`，每帧把解码帧画进 GL 纹理再交 Flutter 合成）
/// 扛不住这条重缩放链 → 掉帧 / GL 表面重建 → 画面闪烁（用户 BUG-465 亲测「关画质增强后不再闪」）。
///
/// 故移动端（Android/iOS）即便 highQuality 开，也把 EWA polar 链回落成轻量的**可分离**
/// `spline36`（远比 EWA polar 便宜、又明显优于 mpv 默认 bilinear，保留「高画质开关」在移动端的
/// 可感质量差异）；桌面 GPU 扛得住，保持 `ewa_lanczossharp` 原样不降级。这与 [resolvePlatformHwdec]
/// 同范式：只改移动端**实际下发**的滤镜，不改用户可见的 highQuality 开关语义（用户仍可手动开，
/// 移动端下发的是轻量链、自担闪烁风险）。对齐 Windows 端把 `sigmoid-upscaling` 默认关修闪的同类
/// 「中端 GPU 扛不住高画质渲染链」降级思路。highQuality 关时两端一致回落 mpv 默认 bilinear
/// （全量 emit 便于运行时关掉高画质时复位）。
///
/// [isMobile] 默认取 `Platform.isAndroid || Platform.isIOS`，注入仅为单测。
Map<String, String> resolveScaleProperties(bool highQuality, {bool? isMobile}) {
  if (!highQuality) {
    // 关：显式回落 mpv 默认 bilinear（便于运行时关掉高画质时复位，两端一致）。
    return <String, String>{
      'scale': 'bilinear',
      'cscale': 'bilinear',
      'dscale': 'bilinear',
      'scale-antiring': '0',
      'cscale-antiring': '0',
    };
  }
  final bool mobile = isMobile ?? (Platform.isAndroid || Platform.isIOS);
  if (mobile) {
    // 移动中端 GPU 扛不住 EWA polar 重缩放 → 闪烁；回落轻量可分离 spline36（TODO-1196）。
    return <String, String>{
      'scale': 'spline36',
      'cscale': 'spline36',
      'dscale': 'mitchell',
      'scale-antiring': '0',
      'cscale-antiring': '0',
    };
  }
  // 桌面：GPU 扛得住，保持高画质 EWA polar 缩放链原样。
  return <String, String>{
    'scale': 'ewa_lanczossharp',
    'cscale': 'ewa_lanczossharp',
    'dscale': 'mitchell',
    'scale-antiring': '0.7',
    'cscale-antiring': '0.7',
  };
}

/// 把 [audioChannels] 偏好解析成「实际下发给 libmpv 的 `audio-channels` 值」。纯函数。
///
/// **根治「特殊多声道布局（如 6.1 `FL+FR+FC+LFE+BL+BR+FLC`）无声」（BUG-798）。** 用户
/// 4K FLAC 片源音轨是 6.1（含罕见的 `FLC`＝前左中央声道）。mpv 默认 `audio-channels=auto-safe`
/// 会把这个源布局**原样当输出目标**透传给音频输出（AO），而 libswresample **无法为含 `FLC`
/// 的输出布局建重采样矩阵**（FFmpeg 已知限制：FLC/FRC 可在下混**输入**里处理，但不能作
/// **输出**目标）→ `swr_init` 失败 → 整条音频滤镜链建不起来 → 彻底无声（日志
/// `SWR: Output channel layout '7 channels (...FLC)' is not supported` /
/// `libswresample failed to initialize`）；画面正常。
///
/// 修复=对齐 mpv 桌面版「给一组标准布局清单、按 AO 实际能力挑最匹配并自动转换」的做法：
/// `auto-safe` 不再透传源布局，而是下发标准布局白名单 [_standardChannelLayouts]
/// （`7.1,5.1,stereo`，高→低有序）。mpv 会选**第一个 AO 支持的**布局并「converting the audio
/// if necessary」（下混/上混）——7.1/5.1 环绕设备仍拿到环绕（源 6.1-FLC → 标准 7.1/5.1
/// 重采样，FLC 只在输入端，swr 支持），普通立体声设备回落到永远支持的 `stereo`（下混，
/// 用户听到全部声道内容）。**任何设备都不会再让 FLC 奇异布局成为输出目标 → 不再无声**。
///
/// `stereo` / `mono`（用户显式强制）原样透传，语义不变。这是**对齐 mpv 标准布局协商**的根因
/// 修复，不是给某个片源打特例；不破坏环绕输出（Never break userspace）。
String resolveAudioChannels(String audioChannels) {
  if (audioChannels == 'auto-safe') return _standardChannelLayouts;
  return audioChannels; // stereo / mono（用户显式强制）原样透传。
}

/// [VideoMpvConfig.audioPassthrough] 打开时交给 mpv `audio-spdif` 的码流清单。
///
/// `dts-hd` 已包含 `dts`（mpv 手册：两者同写等价于只写 `dts-hd`）。关闭时下发空串
/// ＝ mpv 默认（全部本地解码），而不是不下发——运行时关掉开关必须真的撤回直通。
const String kAudioPassthroughCodecs = 'ac3,eac3,truehd,dts-hd';

/// 本次实际下发给 mpv `audio-spdif` 的值。纯函数。
///
/// 直通（spdif）时 mpv 手里是压缩码流，**不是 PCM**，凡要改写采样的环节都碰不到它：
/// - 音量 / 静音：mpv 的软件音量在 AO 侧按采样乘增益（`audio/out/ao.c`
///   `process_plane`），只处理 U8/S16/S32/FLOAT/DOUBLE，spdif 格式落进 `default`
///   分支什么也不做——调音量、按静音都**静默失效**（本仓静音就是把音量压 0）；
/// - 倍速：mpv 的自动变速滤镜对非 PCM 只能插 `drop`（`filters/f_auto_filters.c`
///   `aspeed_process`），它按整帧丢弃 / 重复压缩帧来凑速度（af 手册原话「extremely
///   low quality」），听感断续卡顿，保音高也无从谈起。
///
/// 所以直通只在「1 倍速、音量正好 100%、未静音」时生效；任一项不满足就下发空串让
/// mpv 本地解码成 PCM，倍速 / 音量 / 静音照常工作，回到条件内再恢复直通（运行时改
/// `audio-spdif` 会让 mpv 重建音频输出）。[outputVolume] 是**实际可听音量**（静音
/// 时传 0），取值 0..[VideoMpvConfig.volumeMax]；超过 100 的放大同样是按采样乘增益，
/// 对压缩码流无效，所以也退回本地解码。
String resolveAudioSpdif({
  required bool passthrough,
  double playbackSpeed = 1.0,
  double outputVolume = 100.0,
}) {
  if (!passthrough) return '';
  if (playbackSpeed != 1.0) return '';
  if (outputVolume != 100.0) return '';
  return kAudioPassthroughCodecs;
}

/// mpv `audio-channels` 标准布局白名单：高→低有序，末位 `stereo` 永远兜底（不会无声）。
/// 见 [resolveAudioChannels]（BUG-798）。
const String _standardChannelLayouts = '7.1,5.1,stereo';

/// 构建 Android 专用的「10-bit → 8-bit 降位」视频滤镜属性 map（`vf`）。纯函数。
///
/// **根治 realme 8 / Mali-G76「10-bit HEVC 视频闪烁 + 无画面」（TODO-1196；用户 BUG-465
/// 日志：`first frame decoded 1920x1080` 紧接 `[vo/gpu/opengl] OpenGL error OUT_OF_MEMORY`）。**
/// media_kit 在 Android 走**纹理渲染**（`vo=gpu` + `gpu-context=android` + `opengl-es=yes`，
/// libmpv 把解码帧画进 GL 纹理交 Flutter 合成，见 media_kit_video
/// `android_video_controller/real.dart`）。10-bit 帧（`yuv420p10` 等）需 16-bit 纹理格式，
/// Mali-G76 的 GL ES 驱动为该格式分配/上传时 `OUT_OF_MEMORY` → 帧上不了屏（blank），偶发
/// 成功 vs 失败交替 → 闪烁。软解（`hwdec=no`）与 copy 硬解（`auto-copy`）两条路的**公共下游**
/// 都是这段 10-bit GL 上屏，故 [resolvePlatformHwdec] 的 hwdec 改写救不了它——必须在 VO 之前把
/// 帧降到 8-bit。
///
/// 修复=Android 上无条件下发 `vf=format=yuv420p`，让 libmpv 在滤镜链里把 10-bit 帧转成
/// 8-bit `yuv420p`，整条 GL/纹理路径只见 8-bit，绕开 Mali 的 16-bit 纹理 OOM。对**已是**
/// 8-bit yuv420p 的源，`format=yuv420p` 是 no-op（mpv 匹配格式时不做转换），代价极小；
/// 故对全部 Android 设备一致下发（GL 路径本就不该见 10-bit），不是给 realme 8 打特例。
///
/// **仅 Android**：桌面 GL 扛得住 10-bit，iOS 走另一套渲染（Metal），均不下发（原样透传，
/// 零行为变化）。与 [resolvePlatformHwdec] / [resolveScaleProperties] 同范式——只改 Android
/// **实际下发**的属性，不引入用户可见开关（高级用户仍可经 [VideoMpvConfig.rawConf] 的 `vf`
/// 覆盖，raw 最后合并优先）。
///
/// [isAndroid] 默认取 `Platform.isAndroid`，注入仅为单测。
Map<String, String> resolveAndroidPixelFormatProperties({bool? isAndroid}) {
  final bool android = isAndroid ?? Platform.isAndroid;
  if (!android) return const <String, String>{};
  // 10-bit → 8-bit：VO 前降位，绕开 Mali GL ES 的 16-bit 纹理 OOM（BUG-465）。
  return const <String, String>{'vf': 'format=yuv420p'};
}

/// Apple（macOS / iOS）纹理路径的输出色彩目标（`target-prim` / `target-trc`）。纯函数。
///
/// **根治「mac 看视频发灰」（BUG-2861）。** Apple 上 media_kit 让 libmpv 把帧画进一张
/// BGRA `CVPixelBuffer`（`TextureHW` / `TextureSW`），Flutter 按原值采样
/// （`FlutterExternalTexture` 用 `MTLPixelFormatBGRA8Unorm`，不做色彩转换），再合成进
/// 自己那张**固定标记为 sRGB** 的 IOSurface（`FlutterSurface` 的 `kIOSurfaceColorSpace`），
/// 最后由系统合成器按 sRGB 换算到屏幕色彩空间。而 libmpv 在 `target-trc=auto` 下对 SDR
/// 片源**刻意不换 gamma**（vo_gpu `pass_colormanage`：目标 TRC 未知时取片源 TRC），
/// 吐出的是 BT.1886（γ2.4）编码值——γ2.4 的数据被按 sRGB 曲线解码，暗部整体被抬亮
/// （码值 0.1 处亮度约是应有的 2.5 倍），画面发灰、黑不下去。
///
/// IINA 的 SDR 分支是同一个问题的标准解法：把视频图层的色彩空间设成屏幕色彩空间，并把
/// 屏幕 ICC 交给 mpv（`icc-profile`），让 mpv 按「图层真正被解释成的色彩空间」做色彩
/// 管理（`VideoView.setICCProfile`）。我们的图层由 Flutter 持有、固定是 sRGB，改不了，
/// 所以对应做法是把 mpv 的输出目标直接钉成 sRGB：BT.709 原色 + sRGB 传递函数，由 mpv
/// 把 BT.1886 正确换算到 sRGB，合成器那一步才是对的。HDR 片源照旧走 `tone-mapping`，
/// 只是映射后的编码从 mpv 默认的 gamma2.2 换成 sRGB（线性光不变，真机实测）。
///
/// **仅 Apple**：iOS 的 Flutter 合成面同样是 sRGB 系、外部纹理同样原值采样（模拟器实测
/// 复现同一现象）。Windows 桌面不做色彩管理（Flutter 交换链的值原样上屏，HDR 直通另走
/// 宿主窗），Android 纹理链路同理，均不下发。
/// 放在 [VideoMpvConfig.rawConf] 之前合并，高级用户仍可在 mpv.conf 里覆盖。
///
/// [isApplePlatform] 默认取 `Platform.isMacOS || Platform.isIOS`，注入仅为单测。
Map<String, String> resolveTextureColorTargetProperties({
  bool? isApplePlatform,
}) {
  final bool applePlatform =
      isApplePlatform ?? (Platform.isMacOS || Platform.isIOS);
  if (!applePlatform) return const <String, String>{};
  return const <String, String>{'target-prim': 'bt.709', 'target-trc': 'srgb'};
}

/// Apple 上 HDR 片源映射到 SDR 时，多少尼特落到 SDR 白（mpv `target-peak`）。
///
/// 等于 Apple 的 HDR10 约定：`CAEDRMetadata.hdr10(…opticalOutputScale:)` 的
/// opticalOutputScale 即「映射到 EDR 1.0 的尼特数」，系统播放器取 100。
const String kAppleHdrSdrWhiteNits = '100';

/// Apple（macOS / iOS）纹理路径上 HDR 片源的色调映射目标峰值（`target-peak`）。纯函数。
///
/// **根治「iOS 播 HDR 片比系统播放器暗一截」。** 随包 libmpv 0.36 的 gl_video 把
/// `MP_REF_WHITE`（203 尼特，BT.2408 参考白）当线性 1.0，SDR 目标的峰值也取 1.0：
/// 片源里 203 尼特才到 SDR 白，按 100 尼特漫散白调色的画面（流媒体 HDR 的常态）整体
/// 只剩一半线性亮度——sRGB 码值约 ×0.73，高光、肤色一起暗。系统播放器（AVPlayer）
/// 把 100 尼特放在 SDR 白，同一帧亮出一倍（用户 2026-12-16 对比截图）。
/// `target-peak=100` 让 gl_video 把峰值压到 100 尼特后再按它归一（`pass_color_map`
/// 末尾 `color /= dst.sig_peak`），即 100 尼特 → SDR 白，高于它的部分照旧色调映射。
///
/// **只对 HDR 片源下发**：SDR 片源的峰值是 1.0（=203 尼特），`target-peak=100` 会让
/// SDR 也被色调映射、整体提亮，所以 SDR 片源必须回到 `auto`。片源是否 HDR 要等
/// `video-params` 到位才知道，由控制器在开片时先按 SDR 下发、参数到位后改写。
///
/// HDR 真直通（EDR）在 Apple 上做不到：外部纹理是 BGRA8 `CVPixelBuffer`、合成面固定
/// sRGB（见 [resolveTextureColorTargetProperties]），能做的只有把这次映射对齐系统。
/// 其它平台不下发（Windows SDR 屏 / Android 维持 mpv 默认约定）。rawConf 里写了
/// `target-peak` 的照旧以 rawConf 为准。
///
/// [isApplePlatform] 默认取 `Platform.isMacOS || Platform.isIOS`，注入仅为单测。
Map<String, String> resolveTextureHdrTargetPeakProperties({
  required bool sourceHdr,
  bool? isApplePlatform,
}) {
  final bool applePlatform =
      isApplePlatform ?? (Platform.isMacOS || Platform.isIOS);
  if (!applePlatform) return const <String, String>{};
  return <String, String>{
    'target-peak': sourceHdr ? kAppleHdrSdrWhiteNits : 'auto',
  };
}

Map<String, String> buildMpvProperties(
  VideoMpvConfig config, {
  bool? isAndroid,
  bool? isMobile,
  bool? isWindows,
  bool? isApplePlatform,
  bool sourceHdr = false,
  bool? nvdecHigh10Capable,
  double playbackSpeed = 1.0,
  double outputVolume = 100.0,
}) {
  final Map<String, String> out = <String, String>{};
  // 解码：Android 纹理渲染下把 surface-直渲的 auto-safe 改写成 copy 变体（BUG-465）；
  // Windows GL 纹理渲染下把 auto* 改写成 D3D11 在前的显式列表（BUG-1639），显卡确认
  // 能硬解 H.264 High 10 时 auto-safe 末尾加 nvdec-copy（BUG-3315）。
  out['hwdec'] = resolvePlatformHwdec(
    config.hwdec,
    isAndroid: isAndroid,
    isWindows: isWindows,
    nvdecHigh10Capable: nvdecHigh10Capable,
  );
  // Android 10-bit → 8-bit 降位：VO 前 vf=format=yuv420p 绕开 Mali GL 16-bit 纹理 OOM
  // （TODO-1196 / BUG-465 根因）；桌面/iOS 不下发。见 [resolveAndroidPixelFormatProperties]。
  out.addAll(resolveAndroidPixelFormatProperties(isAndroid: isAndroid));
  // 画质：scale 链——桌面高质量 EWA polar，移动端回落轻量 spline36 修闪（TODO-1196）；
  // off=mpv 默认 bilinear，便于运行时复位。见 [resolveScaleProperties]。
  out.addAll(resolveScaleProperties(config.highQuality, isMobile: isMobile));
  out['deband'] = config.deband ? 'yes' : 'no';
  out['dither-depth'] = config.dither ? 'auto' : 'no';
  if (config.interpolation) {
    out['interpolation'] = 'yes';
    out['video-sync'] = 'display-resample';
    out['tscale'] = 'oversample';
  } else {
    out['interpolation'] = 'no';
    out['video-sync'] = 'audio';
  }
  out['deinterlace'] = config.deinterlace ? 'yes' : 'no';
  out['sigmoid-upscaling'] = config.sigmoidUpscaling ? 'yes' : 'no';
  out['correct-downscaling'] = config.correctDownscaling ? 'yes' : 'no';
  // 画面几何
  out['video-rotate'] = config.videoRotate.toString();
  out['video-zoom'] = config.videoZoom.toString();
  out['video-aspect-override'] = config.aspectOverride;
  out['panscan'] = config.panscan.toString();
  // 色彩均衡
  out['brightness'] = config.brightness.toString();
  out['contrast'] = config.contrast.toString();
  out['saturation'] = config.saturation.toString();
  out['gamma'] = config.gamma.toString();
  out['hue'] = config.hue.toString();
  // 音频
  out['audio-delay'] = (config.audioDelayMs / 1000).toString(); // 秒
  out['audio-pitch-correction'] = config.audioPitchCorrection ? 'yes' : 'no';
  // 声道：auto-safe 下发标准布局白名单（7.1,5.1,stereo）而非透传源布局，绕开含 FLC
  // 的奇异布局做输出目标时 libswresample 无法初始化 → 无声（BUG-798）。见
  // [resolveAudioChannels]；stereo/mono（用户显式强制）原样透传。
  out['audio-channels'] = resolveAudioChannels(config.audioChannels);
  out['audio-normalize-downmix'] = config.normalizeDownmix ? 'yes' : 'no';
  // 音量上限：mpv 拒收超过 `volume-max` 的 `volume`，必须先于音量下发（[load] 里
  // 本 map 在 setVolume 之前应用）。
  out['volume-max'] = config.volumeMax.toString();
  // 直通只在 1 倍速、满音量、未静音时生效，否则本地解码（见 [resolveAudioSpdif]）。
  out['audio-spdif'] = resolveAudioSpdif(
    passthrough: config.audioPassthrough,
    playbackSpeed: playbackSpeed,
    outputVolume: outputVolume,
  );
  // HDR→SDR 色调映射。两条都**只在真的需要色调映射时**起作用，SDR 片源不受影响，
  // 所以无条件下发即可，不必按片源门控。见 [VideoMpvConfig.hdrToneMapping] 对
  // 「为什么是映射质量而不是 HDR 直通」的说明。
  out['tone-mapping'] = config.hdrToneMapping;
  out['hdr-compute-peak'] = config.hdrComputePeak;
  // Apple：输出目标钉成 Flutter 合成面的 sRGB，否则 BT.1886 被按 sRGB 解释、画面发灰
  // （BUG-2861）。见 [resolveTextureColorTargetProperties]。
  out.addAll(
    resolveTextureColorTargetProperties(isApplePlatform: isApplePlatform),
  );
  // Apple：HDR 片源 100 尼特落到 SDR 白，与系统播放器一致；SDR 片源 auto。
  // 见 [resolveTextureHdrTargetPeakProperties]。
  out.addAll(
    resolveTextureHdrTargetPeakProperties(
      sourceHdr: sourceHdr,
      isApplePlatform: isApplePlatform,
    ),
  );
  // 播放
  out['loop-file'] = config.loopFile ? 'inf' : 'no';
  // 原始 mpv.conf：最后合并，同 key 覆盖结构化项
  out.addAll(parseMpvConf(config.rawConf));
  return out;
}

/// mpv 拒绝写入的常见错误码（`client.h` 的 `mpv_error`），只给日志起名字用。
const Map<int, String> _kMpvErrorNames = <int, String>{
  -1: 'event queue full',
  -2: 'out of memory',
  -3: 'uninitialized',
  -4: 'invalid parameter',
  -5: 'option not found',
  -6: 'unsupported option format',
  -7: 'option error',
  -8: 'property not found',
  -9: 'unsupported property format',
  -10: 'property unavailable',
  -11: 'property error',
  -12: 'command error',
};

/// 按 [props] 的**顺序**逐条把 mpv 属性写进 [player]（仅 libmpv 后端生效），全仓
/// 批量下发属性的唯一实现（BUG-4911）。
///
/// - 逐条 await：libmpv 的异步写不保序（`client.h`：「Asynchronous calls may be
///   reordered」），`volume-max` 先于 `volume`、rawConf 最后覆盖结构化项这类依赖顺序
///   的组合只有等上一条回包再发下一条才成立。
/// - 拒绝写入留痕：经 media_kit 补丁的 `setPropertyWithResult` 拿 mpv 的结果码，被拒
///   （属性名拼错 / 值非法 / 运行时不可设）的那条写一行 `[mpv-prop]` 日志，再继续下一
///   条——一条坏值不拖累其余配置。只记属性名与错误，不记值（`http-header-fields` /
///   `http-proxy` 的值带凭据）。
/// - 播放器已销毁（结果码 `uninitialized` 或写入抛出）：后面的写都没有意义，整批放弃。
///
/// `player.platform` 为 null 或不是 libmpv 后端时整批 no-op。
Future<void> setMpvPropertiesInOrder(
  Player player,
  Map<String, String> props,
) async {
  final dynamic native = player.platform;
  if (native == null) return;
  for (final MapEntry<String, String> e in props.entries) {
    final int code;
    try {
      code = await native.setPropertyWithResult(e.key, e.value) as int;
    } on NoSuchMethodError {
      // 不是 libmpv 后端（网页播放器的 PlatformPlayer 没有 mpv 属性）：整批 no-op。
      return;
    } catch (error) {
      debugPrint('[mpv-prop] ${e.key}: write aborted ($error)');
      return;
    }
    if (code >= 0) continue;
    if (code == _kMpvErrorUninitialized) return;
    debugPrint(
      '[mpv-prop] ${e.key} rejected: ${_kMpvErrorNames[code] ?? 'error'} ($code)',
    );
  }
}

/// `MPV_ERROR_UNINITIALIZED`：补丁在播放器销毁后返回它。
const int _kMpvErrorUninitialized = -3;

/// 把 [config] 应用到 media_kit [player]（仅 libmpv 后端/桌面生效）。
///
/// 经 [setMpvPropertiesInOrder] 按序下发：被拒的单条留痕后跳过，不影响其余属性与播放。
///
/// [playbackSpeed] / [outputVolume] 是当前倍速与实际可听音量，只用来判定直通是否
/// 生效（[resolveAudioSpdif]）。
Future<void> applyMpvConfigToPlayer(
  Player player,
  VideoMpvConfig config, {
  double playbackSpeed = 1.0,
  double outputVolume = 100.0,
  bool sourceHdr = false,
}) async {
  await setMpvPropertiesInOrder(
    player,
    buildMpvProperties(
      config,
      playbackSpeed: playbackSpeed,
      outputVolume: outputVolume,
      sourceHdr: sourceHdr,
    ),
  );
}

/// 判断 [uri] 是否为 http(s) 网络流（远端直传）。本地 `file://` / 裸路径返回 false。
///
/// 远端视频经 host 直传，URI 是 [FushiSyncServer] 签发的 `http://…/stream?token=…`；
/// 本地播放是 `File(path).uri`（`file://…`）。仅网络流才需要网络缓存调优，本地文件
/// 注入这些属性既无收益又可能浪费内存（见 [buildNetworkCacheProperties]）。纯函数。
///
/// `edl://` 拼接流按**各段**判：任何一段是 http(s) 就是网络流（互联 host 的蓝光
/// 标题、本地加密盘的解密回环），scheme 本身说明不了什么。
bool isNetworkStreamUri(String uri) {
  if (uri.startsWith('edl://')) {
    return decodeEdlSources(uri).any(isNetworkStreamUri);
  }
  final Uri? parsed = Uri.tryParse(uri);
  if (parsed == null) return false;
  final String scheme = parsed.scheme.toLowerCase();
  return scheme == 'http' || scheme == 'https';
}

/// 构建**网络流**专用的 libmpv 缓存/预读属性 map（`属性名→值`）。纯函数。
///
/// 仅用于远端 http(s) 直传（局域网 host → 客户端）；缓解 WiFi 抖动导致的卡顿重缓冲。
/// **不做转码/降码率**——只调 libmpv 的网络缓冲行为，保守取值避免爆内存。
///
/// media_kit 创建 player 时已设 `network-timeout=5` / `cache=yes` /
/// `demuxer-max-bytes=32MiB`（见 media_kit `native/player/real.dart` 的初始化块）。
/// 这些默认值对局域网 WiFi 流偏紧：
///
/// - `network-timeout=30`：默认 5s 太激进——WiFi 短暂抖动超过 5s 就会撕掉 HTTP 连接
///   触发整段重连。放宽到 30s，让瞬时停顿靠缓存撑过去而非断流。
/// - `cache=yes`：显式确认开启流缓存（media_kit 默认已开，远端流再确认一次）。
/// - `cache-on-disk=no`：缓存只放内存。media_kit 初始化设了 `cache-on-disk=yes`，但它以
///   `config=no` 启动 libmpv、没有 `cache-dir`，mpv 每次开流都报「Failed to create file
///   cache」再退回内存缓存（BUG-4121）。下面的字节上限本就按内存缓存定的，这里显式钉死。
/// - `demuxer-max-bytes=128MiB`（桌面）：缓存的**真实约束**。mpv 文档明确「cache 开启
///   时实际预读量受 demuxer-max-bytes 限制」；默认 32MiB 在 ~40Mbps REMUX 下只够约
///   6s，抖动一下就空。提到 128MiB（~40Mbps 约 25s / 典型 15Mbps 约 68s）给足缓冲。
///   只一段视频会话用一份缓冲，dispose 即释放，128MiB 桌面可接受。
/// - `demuxer-max-back-bytes=64MiB`（桌面）：向后缓冲（往回 seek 不重新拉流），取前向一半。
/// - `cache-secs=30`（桌面）：目标预读 30s（受上面字节上限封顶）。mpv 文档：cache 开启时
///   cache-secs 覆盖 demuxer-readahead-secs，故网络流用 cache-secs 控预读时长（而非
///   demuxer-readahead-secs——后者在 cache 开启时「基本被忽略」）。
///
/// **移动端分档**（[isMobile]，默认取 `Platform.isAndroid || Platform.isIOS`，注入仅为
/// 单测）：前向 32MiB / 后向 16MiB / cache-secs 20。iOS 对前台 app 的内存 jetsam 线
/// 远低于桌面（多数机型 1~2GB 就杀），128+64MiB 的 demuxer 缓冲叠上解码器 surface、
/// 远端封面 ImageCache 与 WebView 后，Jellyfin / Emby 远端播放整机就近在被杀线上——
/// 用户报「iOS 远端播放闪退 / 卡死」。48MiB 总量在典型 15Mbps 下仍够 ~17s 前向预读，
/// 足以撑过 WiFi 抖动；桌面维持原值不动。
///
/// 所有属性均为 libmpv 运行时可设属性（经 `mpv_set_property_string`），由
/// [applyNetworkCachePropertiesToPlayer] 在 `player.open` **之前**逐条 best-effort
/// 注入——`network-timeout` 约束的是 loadfile 发出的第一个请求，open 之后再设对本次
/// 加载已经无效（media_kit 建 Player 时钉的 5s 会原封不动地吃掉首开）。
/// 下发给 libmpv 的 `network-timeout`（秒）。播放页对网络流的「压根没打开」判定以它
/// 为基准：mpv 自己的连接超时都到了还没打开，就不再是弱网慢握手。
const int kMpvNetworkTimeoutSeconds = 30;

/// 下发给 libmpv 的 `stream-lavf-o` 断流重连选项。
///
/// Android / iOS / macOS / Linux 与 HLS/lavf 路径走 FFmpeg `http` 协议：这里只管**已经
/// 打开、读到一半**的连接断了要重连（`reconnect_streamed` 把非 seekable 流也算上）。
///
/// 有意不开 `reconnect_on_http_error` / `reconnect_on_network_error`：它们管的是**打开
/// 阶段**的失败，而 native 的 HTTP 都经 `AppNativeProxy`——上游连不上时中继一律回 502，
/// 5xx 与 302 签名过期的重试也由中继在传输层做完。FFmpeg 再把这个 502 退避重试几轮，
/// 只会让死源 / 停播频道的「打不开」晚报几倍的连接超时。用户在
/// [VideoMpvConfig.rawConf] 中手写 `stream-lavf-o` 时仍以后者为准。
const String kMpvNetworkStreamLavfOptions =
    'reconnect=1,reconnect_streamed=1,reconnect_delay_max=5';

Map<String, String> buildNetworkCacheProperties({bool? isMobile}) {
  final bool mobile = isMobile ?? (Platform.isAndroid || Platform.isIOS);
  final int forwardBytes = (mobile ? 32 : 128) * 1024 * 1024;
  final int backBytes = (mobile ? 16 : 64) * 1024 * 1024;
  return <String, String>{
    'cache': 'yes',
    'cache-on-disk': 'no',
    'cache-secs': mobile ? '20' : '30',
    'demuxer-max-bytes': '$forwardBytes',
    'demuxer-max-back-bytes': '$backBytes',
    'network-timeout': '$kMpvNetworkTimeoutSeconds',
    'stream-lavf-o': kMpvNetworkStreamLavfOptions,
  };
}

/// 仅对**网络流** [sourceUri]（http/https）把 [buildNetworkCacheProperties] 注入
/// media_kit [player]（仅 libmpv 后端/桌面生效）。本地文件 [sourceUri] 直接 no-op。
///
/// 调用点必须在 `player.open` 之前（见 [buildNetworkCacheProperties] 文档与守卫
/// `video_network_timeout_before_open_guard_test.dart`）。
///
/// 经 [setMpvPropertiesInOrder] 按序下发（被拒的单条留痕后跳过）。
Future<void> applyNetworkCachePropertiesToPlayer(
  Player player,
  String sourceUri,
) async {
  if (!isNetworkStreamUri(sourceUri)) return;
  await setMpvPropertiesInOrder(player, buildNetworkCacheProperties());
}

/// 构建「彻底关闭 libmpv 内置字幕渲染 + 禁止自动重选字幕轨」的属性 map。纯函数。
///
/// 根治 TODO-080/092 的双层竞态根因（BUG-190）：[VideoPlayerController.load] 只调一次
/// `setSubtitleTrack(SubtitleTrack.no())` 不够——libmpv 字幕轨列表是 `player.open` 后
/// **异步**解析就绪的，而 mpv 默认 `sub-auto=exact` 会在轨就绪后**自动重新选中**内嵌
/// 字幕轨，覆盖掉先前的 `no()`。被重选的轨经 `sub-visibility=yes` 渲染成画面像素字幕，
/// 与 media_kit 的内置 `SubtitleView`（也监听 `player.state.subtitle`）一起叠在 Fushi
/// 可点 [VideoSubtitleOverlay] 之上 → 字幕透明随机、点字幕穿透落空、横竖屏残留黑底。
///
/// 字幕在 Fushi 一律走可点 overlay（外挂 sidecar 解析成 cue、内嵌文本轨经
/// `_loadEmbeddedSubtitleIfNeeded` 抽取成 cue），libmpv 不该自己渲染任何字幕：
/// - `sub-auto=no`：禁止 libmpv 自动加载/选择字幕轨——根治「轨就绪后被自动重选」竞态。
/// - `sub-visibility=no`：即便某轨仍被选中（含图形 PGS 轨的画面渲染），也不渲染画面字幕。
///
/// **例外**：图形内封字幕（PGS/DVD 等位图，[selectEmbeddedGraphicTrack]）必须靠 libmpv
/// 画面渲染（无文本可查词，BUG-122 兜底），那条路径会自行把 `sub-visibility` 打开，
/// 故这里的默认抑制不影响它（见 [buildGraphicSubtitleVisibilityProperties]）。
Map<String, String> buildSubtitleSuppressionProperties() {
  return <String, String>{'sub-auto': 'no', 'sub-visibility': 'no'};
}

/// 图形内封字幕（PGS 等）走 libmpv 画面渲染时，重新打开画面字幕可见性。纯函数。
///
/// 与 [buildSubtitleSuppressionProperties] 配对：默认全程 `sub-visibility=no`（字幕走
/// 可点 overlay），仅当用户选了**没有文本 cue 的图形轨**（[selectEmbeddedGraphicTrack]）
/// 时才把可见性打开，让 libmpv 把位图字幕画到画面上。`sub-auto` 仍保持 `no`——轨由代码
/// 显式 `setSubtitleTrack` 选定，不交给 mpv 自动选。
Map<String, String> buildGraphicSubtitleVisibilityProperties() {
  return <String, String>{'sub-visibility': 'yes'};
}

/// 图形字幕 seek 后让「正在显示的那一句」立刻出现的预读属性（BUG-3104）。纯函数。
///
/// 图形字幕（PGS / VobSub）由 libmpv 画面渲染，一句字幕只有一个「开始显示」的包。
/// 往回跳到某句**中间**时，demuxer 从目标附近的关键帧开始读，那句的开始包在更早的
/// 位置，于是这句不显示、要等下一句开头才出字幕。文本字幕不受影响：Dart overlay 每拍
/// 按当前时间从全部 cue 里重新求当前句。
///
/// - Matroska：`demuxer-mkv-subtitle-preroll=yes` + 10 s 预读窗口。mpv 默认 `index`
///   只在文件带 CueDuration / CueRelativePosition 索引时预读、窗口仅 1 s（无索引）；
///   这里只多读数据、不解码，代价小。
/// - 其它容器（BD 的 m2ts / ts 等）mpv 没有字幕预读，只能用 `hr-seek-demuxer-offset`
///   让精确 seek 从目标前 [kGraphicSubtitleSeekOffsetSeconds] 秒开始解复用（要多解码
///   这段音视频，seek 稍慢）。实测 libmpv（本仓随包）：m2ts 里往回跳到一句开始后
///   1.8 s 处，默认不显示，设 offset 后与该句正常显示的画面逐像素一致。
///
/// [matroska] 由当前文件的 `file-format` 决定；拿不到时传 false（两条都下发，宁可 seek
/// 慢一点也要显示对）。
Map<String, String> buildGraphicSubtitleSeekPrerollProperties({
  required bool matroska,
}) {
  return <String, String>{
    'demuxer-mkv-subtitle-preroll': 'yes',
    'demuxer-mkv-subtitle-preroll-secs': '10',
    'hr-seek-demuxer-offset': matroska
        ? '0'
        : kGraphicSubtitleSeekOffsetSeconds.toString(),
  };
}

/// 非 Matroska 容器里图形字幕的 seek 解复用提前量（秒），覆盖常见的一句字幕时长。
const int kGraphicSubtitleSeekOffsetSeconds = 6;

/// 离开图形字幕渲染时把 [buildGraphicSubtitleSeekPrerollProperties] 改过的属性还原成
/// mpv 默认值（文本字幕走 overlay，不需要预读，也不该为它多付 seek 代价）。纯函数。
Map<String, String> buildDefaultSubtitleSeekPrerollProperties() {
  return <String, String>{
    'demuxer-mkv-subtitle-preroll': 'index',
    'demuxer-mkv-subtitle-preroll-secs': '1',
    'hr-seek-demuxer-offset': '0',
  };
}

/// mpv `file-format`（逗号分隔的 demuxer 名）是否 Matroska / WebM。
bool isMatroskaFileFormat(String? fileFormat) {
  if (fileFormat == null) return false;
  final String f = fileFormat.toLowerCase();
  return f.contains('mkv') || f.contains('matroska') || f.contains('webm');
}

/// 副字幕交给 libmpv「只解码不画」的属性 map（远端直出容器、服务器抽不出的内嵌
/// 文本轨作副字幕，[VideoPlayerController.selectEmbeddedSecondaryTextTrackViaPlayer]）。
/// 纯函数。
///
/// `secondary-sub-visibility` **必须排在** `secondary-sid` 前面：
/// [applySubtitleMpvPropertiesToPlayer] 按 map 顺序逐条下发，先选轨会让 libmpv 把
/// 副字幕画进画面一瞬。它默认 `yes`，且与主字幕的 `sub-visibility` 各管各的——
/// 主字幕的抑制（[buildSubtitleSuppressionProperties]）盖不到副字幕槽。
Map<String, String> buildSecondarySubtitleDecodeProperties(String trackId) {
  return <String, String>{
    'secondary-sub-visibility': 'no',
    'secondary-sid': trackId,
  };
}

/// 构建图形字幕调轴用的 libmpv `sub-delay` 属性 map（`属性名→值`）。纯函数。
///
/// 文本字幕走可点 overlay（cue 同步），其偏移由 [effectiveSubtitlePositionMs] 在
/// Dart 侧完成，**不**经 libmpv；但图形内封字幕（PGS/DVD 等位图，
/// [VideoPlayerController.selectEmbeddedGraphicTrack]）由 libmpv 画面渲染，Dart 的
/// cue 偏移对它无效——必须把延迟下发到 libmpv 的 `sub-delay`（BUG-301）。
///
/// 单位换算：`_delayMs` 与 mpv `sub-delay` 语义同向（正＝字幕延后），故
/// `sub-delay = delayMs / 1000`（秒），不翻符号。
///
/// **不进 [VideoMpvConfig]/[buildMpvProperties]**：`sub-delay` 是每视频的字幕调轴
/// 状态（per-video），不是 mpv 全局画质/音频偏好；与 `audio-delay`（真实音频轨移位，
/// 属全局配置）正交。与 [buildGraphicSubtitleVisibilityProperties] 同范式，可单测。
Map<String, String> buildSubtitleDelayProperty(int delayMs) {
  return <String, String>{'sub-delay': (delayMs / 1000).toString()};
}

/// 把 [props]（字幕抑制/可见性属性）逐条 best-effort 注入 media_kit [player]。
///
/// 经 [setMpvPropertiesInOrder] 按序下发，仅 libmpv 后端生效；被拒的单条留痕后跳过，
/// 不影响播放。
Future<void> applySubtitleMpvPropertiesToPlayer(
  Player player,
  Map<String, String> props,
) => setMpvPropertiesInOrder(player, props);

/// 构建防盗链 header 注入用的 libmpv `http-header-fields` 属性 map（TODO-850 阶段①）。
/// 纯函数。
///
/// libmpv 的 `http-header-fields` 是 `Field: value` 列表属性，给网络流请求附加自定义
/// HTTP 头（典型用于带 Referer / User-Agent 的防盗链直链）。media_kit 经
/// `mpv_set_property_string` 逐条设属性，列表项以逗号分隔——故把每个 `key: value`
/// 拼成 `Key: Value` 再连接。[headers] 为空时返回空 map（调用方据此不下发，
/// 普通流 / 本地文件零影响）。
///
/// **每一项都带 mpv 列表选项的 `%<字节数>%` 长度前缀**（BUG-2617）。裸逗号连接会
/// 把**值里本来就有的逗号**当成分隔符：在线视频源扩展给的 `User-Agent` 几乎人手一个
/// `Mozilla/5.0 (…) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/…`，那个
/// `(KHTML, like Gecko)` 一拆，就变成「半条 UA」+「` like Gecko) Chrome/…` 这种没有
/// 冒号的垃圾项」一起发给 CDN，防盗链站点直接拒；观感是点开在线源必转圈到超时。
/// mpv 对列表选项提供的转义就是长度前缀（`--http-header-fields=%11%Hello,World`），
/// 逐项声明字节长度后，值里的逗号不再参与分隔。长度按 UTF-8 字节数算（mpv 按字节
/// 截取），不是 Dart 的 UTF-16 码元数。
///
/// **不进 [VideoMpvConfig]/[buildMpvProperties]**：header 是每条流的会话级防盗链
/// 凭据（per-stream，阶段①只在 session 内有效、不落 DB），不是全局画质/音频偏好；
/// 与字幕调轴 `sub-delay`（[buildSubtitleDelayProperty]）同范式独立可测。
Map<String, String> buildHttpHeaderFieldsProperty(Map<String, String> headers) {
  if (headers.isEmpty) return const <String, String>{};
  final List<String> fields = <String>[
    for (final MapEntry<String, String> e in headers.entries)
      if (e.key.trim().isNotEmpty) '${e.key.trim()}: ${e.value.trim()}',
  ];
  if (fields.isEmpty) return const <String, String>{};
  return <String, String>{
    'http-header-fields': fields.map(encodeMpvListItem).join(','),
  };
}

/// 把一个列表项里的逗号转义成 `\,`，使它不再被当作项分隔符。纯函数（测试直接钉它）。
///
/// **不能用 `%<字节数>%` 长度前缀**：那套语法属于 suboption / object settings / path
/// 解析（`read_subparam`），字符串列表（`OPT_STRINGLIST`，`http-header-fields` 就是）
/// 的分项只走 `get_nextsep`，只认反斜杠转义。随包 libmpv 实测（`mpv_set_property_string`
/// 写、`MPV_FORMAT_NODE` 读回真实项数组）：
///   `%103%User-Agent: …(KHTML, like Gecko)…`
///     → ['%103%User-Agent: …(KHTML', ' like Gecko)…']  ← 前缀原样留在头名里，逗号照拆
///   `User-Agent: …(KHTML\, like Gecko)…`
///     → ['User-Agent: …(KHTML, like Gecko)…']          ← 正确
/// Aniyomi 在同一位置做的也是这个替换。
///
/// 反斜杠本身**不是**通用转义符（实测 `a\b` / `a\\b` 都原样保留，只有 `\,` 这一个
/// 序列会被吃掉），所以这里只转义逗号、不动其它字符。唯一表达不出的边角是「值以反斜杠
/// 结尾」——那时尾部的 `\` 会把紧随的分隔逗号吃掉、与下一项并成一条；HTTP 头值以反斜杠
/// 结尾现实中不存在，Aniyomi 同样不处理。
@visibleForTesting
String encodeMpvListItem(String item) => item.replaceAll(',', '\\,');

/// 仅当 [headers] 非空时，把 [buildHttpHeaderFieldsProperty] 注入 media_kit [player]
/// （仅 libmpv 后端/桌面生效）。空 header 直接 no-op（普通流/本地文件零影响）。
///
/// 经 [setMpvPropertiesInOrder] 下发（被拒留痕，不记值）。
Future<void> applyHttpHeaderFieldsToPlayer(
  Player player,
  Map<String, String> headers,
) async {
  final Map<String, String> props = buildHttpHeaderFieldsProperty(headers);
  if (props.isEmpty) return;
  await setMpvPropertiesInOrder(player, props);
}

/// 清掉上一片下发的 `http-header-fields`：libmpv 属性跨 `open` 持久，换集复用同一
/// Player 时上一站的 Referer 会带到下一站（在线源扩展多集连播换 hoster 是常态，
/// 严格防盗链 CDN 直接 403）。只在此前真下发过时调用（见 controller）。
Future<void> clearHttpHeaderFieldsOnPlayer(Player player) =>
    setMpvPropertiesInOrder(player, kClearHttpHeaderFieldsProperty);

/// [clearHttpHeaderFieldsOnPlayer] 下发的属性（测试可见）。
const Map<String, String> kClearHttpHeaderFieldsProperty = <String, String>{
  'http-header-fields': '',
};

// ── 恢复起播位置：作为**加载参数**下发（BUG-1288）──────────────────────────────

/// 把 [positionMs] 格式化成 libmpv `start` 选项接受的秒值字符串（`45.000`）。
///
/// 纯函数，供 [applyMpvStartPosition] 与单测共用。负值 clamp 到 0。
String formatMpvStartSeconds(int positionMs) {
  final int ms = positionMs < 0 ? 0 : positionMs;
  return (ms / 1000).toStringAsFixed(3);
}

/// 把「本次 loadfile 的起播位置」作为**加载参数**下发给 libmpv（`start` 选项）。
///
/// 根因（BUG-1288）：media_kit 的 `open()` 把 `playlist-pos` 写在整个命令序列的**最后**
/// （media_kit-1.2.6 `player/native/player/real.dart:228`），那才是真正触发 mpv 加载文件
/// 的一步，而 `open()` **不等它完成**就返回。此时 `duration` 属性可能已就绪（旧实现的
/// [VideoPlayerController] 据此判定「可以 seek 了」），但 mpv 仍在 loadfile 流程中——发过去
/// 的 seek 会被随后完成的加载按 `start`（默认 0）覆盖，表现为「画面闪过断点那一帧又跳回
/// 开头」。Android 模拟器实测必现（断点 45s，位置从 0 一路播到 17.9s，duration 报的
/// 90023 完全正确、near-end 判定未触发，即 seek 确已发出却没保住）；桌面因命令消化快
/// 而只是偶发，这正是 BUG-179「Android 尤甚」的同一个洞——那次只补了守护宽限，没修
/// seek 落地本身。
///
/// 修法是把「从哪开始」从**加载后的操作**改成**加载参数**：mpv 在 loadfile 完成时本就
/// 按 `start` 定位，写进去就没有「加载完再 seek」的竞态窗口可言。不是加延迟/重试掩盖
/// 症状，而是让这个特殊情况不存在。
///
/// 仅 libmpv 后端有效。非 libmpv（`player.platform` 无 `setProperty`）或属性被拒时返回
/// false，调用方回退到既有的「open 后 seek」路径，行为与修复前一致。
Future<bool> applyMpvStartPosition(Player player, int positionMs) async {
  if (positionMs <= 0) return false;
  final dynamic native = player.platform;
  if (native == null) return false;
  try {
    await native.setProperty('start', formatMpvStartSeconds(positionMs));
    return true;
  } catch (_) {
    return false; // 非 libmpv / 属性被拒：调用方回退到 open 后 seek。
  }
}

/// 复位 `start`（`none` = mpv 默认从头）。
///
/// `start` 是**全局选项**，一旦写入会影响该 [Player] 后续**每一次** loadfile；换集与画质
/// 切档都复用同一个 Player 实例（见 [VideoPlayerController.load] 的复用注释），不清掉会
/// 让下一集也从上一集的断点秒数起播。故本次加载定位完成后必须立即清除。
///
/// best-effort：与 [applyMpvConfigToPlayer] 同范式，失败静默吞掉（清不掉最坏是下次
/// loadfile 多一次起播位置，由调用方的 near-end/seek 兜底修正）。
Future<void> clearMpvStartPosition(Player player) async {
  final dynamic native = player.platform;
  if (native == null) return;
  try {
    await native.setProperty('start', 'none');
  } catch (_) {
    // 非 libmpv / 属性被拒：no-op。
  }
}
