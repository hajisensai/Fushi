import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:fushi/src/media/video/video_mpv_config.dart'
    show resolveTextureHdrTargetPeakProperties;
import 'package:fushi_engine/media/video/video_dynamic_range.dart';
import 'package:fushi_platform/fushi_channels.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Windows HDR / 10-bit 输出（`docs/specs/2026-10-06-hdr-in-flutter-compositor.md`）。
///
/// 视频始终是 Flutter 里的一张纹理（`vo=libmpv` → ANGLE 共享纹理）。HDR 输出时打了
/// `ci/patches/flutter-engine` 补丁的引擎把自己的交换链切成 FP16 scRGB，视频纹理切成
/// RGBA16F 线性光，界面与视频在同一张画布、同一次 present 里合成；不输出 HDR 时就是
/// 普通 8-bit 纹理，HDR 片源由 mpv 色调映射到 SDR。
///
/// 早先另有一条「宿主窗直通」：libmpv 的 `vo=gpu-next` 画进钉在主窗正后方的独立顶层
/// 窗口，主窗挖洞透出它。两个窗口在全屏切换 / 移动 / 层级变化时会错位（BUG-2964），
/// 合成器内 HDR 落地后它只剩杜比视界 P5 与引擎不支持时的退路；Windows 随包 libmpv
/// 打上 `mpv-gl-dovi-p5.patch` 后连这条退路也不需要了，整套宿主窗已删除。
///
/// 模式切换不重建 Player：字幕轨、进度、着色器全部保留。
enum VideoHdrOutputMode {
  /// 显示器处于 HDR 模式且片源是 HDR（bt.2020 + PQ/HLG）时输出 HDR，否则 SDR。
  auto('auto'),

  /// 只要在 Windows 就输出 HDR / 10-bit（SDR 片源也受益于更高位深）。
  always('always'),

  /// 永远 SDR 输出。
  off('off');

  const VideoHdrOutputMode(this.storageValue);

  final String storageValue;

  static VideoHdrOutputMode fromStorage(String? value) {
    for (final VideoHdrOutputMode m in values) {
      if (m.storageValue == value) return m;
    }
    return VideoHdrOutputMode.auto;
  }
}

/// 偏好键（Drift `preferences`）。
const String kVideoHdrOutputPref = 'video_hdr_output';

/// `DXGI_COLOR_SPACE_RGB_FULL_G2084_NONE_P2020`：Windows HDR 模式打开时输出的色彩空间。
const int kDxgiColorSpaceHdr10 = 12;

/// `DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709`：普通 SDR 桌面。
const int kDxgiColorSpaceSdr = 0;

/// runner 回报的显示器信息（`IDXGIOutput6::GetDesc1`）。
@immutable
class HdrDisplayInfo {
  const HdrDisplayInfo({
    required this.colorSpace,
    required this.maxLuminance,
    required this.bitsPerColor,
    this.sdrWhiteNits = 0,
  });

  static const HdrDisplayInfo unknown = HdrDisplayInfo(
    colorSpace: -1,
    maxLuminance: 0,
    bitsPerColor: 0,
  );

  final int colorSpace;
  final double maxLuminance;
  final int bitsPerColor;

  /// Windows「SDR 内容亮度」滑块（`DISPLAYCONFIG_SDR_WHITE_LEVEL`，尼特）：HDR 模式下
  /// DWM 把每个 SDR 窗口（含叠在 HDR 视频上的 Flutter 主窗）的 sRGB 1.0 映射到这个
  /// 亮度。0 = 未知（查询失败 / 旧系统）。
  final double sdrWhiteNits;

  /// 显示器当前是否以 HDR10 输出（判据只看当前 colorspace，不看面板能力——
  /// 面板支持 HDR 但 Windows 没开时仍是 SDR）。
  bool get isHdr => colorSpace == kDxgiColorSpaceHdr10;

  @override
  bool operator ==(Object other) =>
      other is HdrDisplayInfo &&
      other.colorSpace == colorSpace &&
      other.maxLuminance == maxLuminance &&
      other.bitsPerColor == bitsPerColor &&
      other.sdrWhiteNits == sdrWhiteNits;

  @override
  int get hashCode =>
      Object.hash(colorSpace, maxLuminance, bitsPerColor, sdrWhiteNits);

  @override
  String toString() =>
      'HdrDisplayInfo(colorSpace: $colorSpace, maxLuminance: $maxLuminance, '
      'bitsPerColor: $bitsPerColor, sdrWhiteNits: $sdrWhiteNits)';
}

/// 片源是否 HDR：libmpv `video-params/primaries` 为 bt.2020 且 `gamma` 为 PQ / HLG。
///
/// 判据本体已收口到 [VideoDynamicRange]（`video_dynamic_range.dart`）——同一个「这片子
/// 是不是 HDR」原先在 mpv、ffprobe、种子标题三处各写一遍、字符串还各不相同。这里保留
/// 成薄壳是因为 HDR 输出判据只关心一个 bool，且调用点/单测都以这个名字为准；语义与归一后的
/// [dynamicRangeFromMpv] 逐位等价。
bool isHdrVideoParams({required String? primaries, required String? gamma}) =>
    dynamicRangeFromMpv(primaries: primaries, gamma: gamma).isHdr;

/// 片源是否带杜比视界 RPU：libmpv `video-params/colormatrix` 报 `dolbyvision`。
///
/// 实测命中两类（`tool/bluray/verify_dovi_p5.py`）：不带兼容基础层的 Profile 5
/// （IPTPQc2 色彩空间，流媒体 WEB-DL 常见），以及 RPU `disable_residual_flag=1` 的
/// Profile 8.1——后者的基础层本身就是 HDR10。P5 的像素不是 YCbCr，不经 RPU 重整
/// 直接按普通 PQ 解就是整片紫/绿「反色」（BUG-2691，先发五虎 S01E01，DoviProfile50）；
/// 纹理渲染器 gl_video 靠 `mpv-gl-dovi-p5.patch` 做重整（见
/// [textureRendererReshapesDolbyVision]），P8.1 则由补丁原样放过、显示 HDR10 基础层。
bool requiresDolbyVisionReshape(String? colormatrix) =>
    colormatrix == 'dolbyvision';

/// 要不要输出 HDR（合成器内 HDR，见文件头）。唯一判据。
///
/// 杜比视界不参与：纹理路径自己会重整（[textureRendererReshapesDolbyVision]），按普通
/// HDR 片源走同一条判据即可。off 永远 SDR——那是用户的显式选择。
bool shouldUseHdrOutput({
  required bool isWindows,
  required VideoHdrOutputMode mode,
  required bool displayHdr,
  required bool sourceHdr,
}) {
  if (!isWindows) return false;
  switch (mode) {
    case VideoHdrOutputMode.off:
      return false;
    case VideoHdrOutputMode.always:
      return true;
    case VideoHdrOutputMode.auto:
      return displayHdr && sourceHdr;
  }
}

/// 随包 libmpv 的纹理路径渲染器（gl_video）是否自带 DV Profile 5 重整。
///
/// 四个平台的随包 libmpv 都打了 `tool/bluray/platforms/patches/mpv-gl-dovi-p5.patch`：
/// gl_video 读帧上的 `AV_FRAME_DATA_DOVI_METADATA`，移植 libplacebo 的重整 +
/// IPT→LMS→RGB 解码（BUG-2691）。Windows 是 `third_party/media_kit_libs_windows_video`
/// 的 `-dovi1` 归档（d3d11va 零拷贝 / 拷回 / 软解实测与 libplacebo 同色），macOS / iOS /
/// Android 是各自插件 `native/` 下的产物。Linux 用系统 libmpv，能力未知。Android 另有一个
/// 前提：帧上要有 DV 元数据，而默认的 mediacodec 硬解不解析 RPU——见
/// [shouldForceSoftwareDecodeForDolbyVision]；Windows 的 d3d11va 是 FFmpeg 自己的 hevc
/// 解码器加硬件加速，RPU 照常挂到帧上。
///
/// 随包 libmpv 的产物名由守卫测试钉住（`dolby_vision_bundled_libmpv_guard_test.dart`），
/// 换回没打补丁的构建时这里必须同步改回 false。
bool textureRendererReshapesDolbyVision({
  required bool isWindows,
  required bool isApplePlatform,
  required bool isAndroid,
}) => isWindows || isApplePlatform || isAndroid;

/// Android 上 DV P5 片源（服务器元数据预先告知）要不要本次开片强制软解。
///
/// 默认 `mediacodec-copy` 硬解走的是独立解码器 `hevc_mediacodec`，不解析 RPU，帧上
/// 没有 DV 元数据，gl_video 的重整补丁就无从下手、照样紫绿；FFmpeg 的 hevc 软解会把
/// RPU 挂到帧上。代价是 4K 10-bit 软解在中低端机上可能掉帧——用户 2026-09-26 拍板
/// 颜色正确优先。
bool shouldForceSoftwareDecodeForDolbyVision({
  required bool isAndroid,
  required bool sourceDolbyVision,
}) => isAndroid && sourceDolbyVision;

/// DV P5 片源在当前平台上是否**画不对**，据此提示用户：只有纹理渲染器不会重整的平台
/// （Linux 系统 libmpv）为 true。
bool dolbyVisionColorsUnsupported({
  bool isWindows = false,
  bool isApplePlatform = false,
  bool isAndroid = false,
  required bool sourceDolbyVision,
}) {
  if (!sourceDolbyVision) return false;
  return !textureRendererReshapesDolbyVision(
    isWindows: isWindows,
    isApplePlatform: isApplePlatform,
    isAndroid: isAndroid,
  );
}

/// libmpv 的 HDR 参考白（`MP_REF_WHITE`）：线性输出里 1.0 对应的尼特数。
const double kMpvReferenceWhiteNits = 203;

/// scRGB 的 1.0 对应的尼特数（DWM 的约定）。
const double kScRgbWhiteNits = 80;

/// 合成器内 HDR（视频留在 `vo=libmpv` 纹理里、Flutter 交换链出 scRGB）的三个亮度
/// 参数，按显示器当前状态算一次，引擎与视频纹理各取所需。
@immutable
class CompositorHdrTarget {
  const CompositorHdrTarget({
    required this.engineSdrWhiteNits,
    required this.referenceWhiteNits,
    required this.targetPeakNits,
  });

  /// 交给引擎：Flutter 界面的白（sRGB 1.0）落到多少尼特。
  final double engineSdrWhiteNits;

  /// 交给视频纹理：libmpv 的 203 尼特参考白落到「界面白」的哪里——等于这个值时
  /// 参考白与界面白同亮。
  final double referenceWhiteNits;

  /// 交给 libmpv：色调映射的目标峰值（≤0 = 让 mpv 自己推断）。
  final double targetPeakNits;

  @override
  bool operator ==(Object other) =>
      other is CompositorHdrTarget &&
      other.engineSdrWhiteNits == engineSdrWhiteNits &&
      other.referenceWhiteNits == referenceWhiteNits &&
      other.targetPeakNits == targetPeakNits;

  @override
  int get hashCode =>
      Object.hash(engineSdrWhiteNits, referenceWhiteNits, targetPeakNits);

  @override
  String toString() =>
      'CompositorHdrTarget(engineSdrWhite: $engineSdrWhiteNits, '
      'referenceWhite: $referenceWhiteNits, peak: $targetPeakNits)';
}

/// 唯一的亮度换算判据。
///
/// - HDR 显示器：界面白 = Windows「SDR 内容亮度」；HDR 片源按绝对亮度出（参考白
///   就是 203 尼特，比界面白亮还是暗取决于用户那个滑块）；面板峰值以上才色调映射。
/// - SDR 显示器（「总是」模式）：scRGB 1.0 就是显示器白，DWM 会截掉更高的值，所以
///   参考白对齐界面白、峰值压到参考白——与 mpv 自己输出到 SDR 屏时的约定一致。
CompositorHdrTarget compositorHdrTarget(HdrDisplayInfo display) {
  if (!display.isHdr) {
    return const CompositorHdrTarget(
      engineSdrWhiteNits: kScRgbWhiteNits,
      referenceWhiteNits: kMpvReferenceWhiteNits,
      targetPeakNits: kMpvReferenceWhiteNits,
    );
  }
  final double white = display.sdrWhiteNits > 0
      ? display.sdrWhiteNits
      : kScRgbWhiteNits;
  return CompositorHdrTarget(
    engineSdrWhiteNits: white,
    referenceWhiteNits: white,
    targetPeakNits: display.maxLuminance,
  );
}

/// 合成器内 HDR 某一步没成时该怎么退：失败的**层级**决定记忆的范围。三种都留在 SDR
/// 纹理路径上（HDR 片源由 mpv 色调映射），不存在别的输出窗口可退。
enum CompositorHdrFallback {
  /// 引擎没开成（原版引擎 / 引擎产物缺 Impeller 路径补丁 / ANGLE 缺扩展）：进程内不会变，记成「不支持」。
  engineUnsupported,

  /// 视频纹理还没建好：先保持 SDR，纹理就绪后重判，不记任何失败。
  awaitTexture,

  /// 这一路纹理拒绝切 HDR：只对当前 Player 记住，换片后再试。
  textureRefused,
}

/// 合成器内 HDR 进入失败时的分流（[engineOn]：引擎交换链切成功；[textureReady]：
/// 视频纹理已建好；[textureOn]：纹理切成功）。都成功返回 null。
///
/// 早先任何一步失败都把整个进程记成「不支持」，一次偶发（纹理晚一帧建好）就让 HDR
/// 一直不可用直到重启 app。
CompositorHdrFallback? compositorHdrFallback({
  required bool engineOn,
  required bool textureReady,
  required bool textureOn,
}) {
  if (!engineOn) return CompositorHdrFallback.engineUnsupported;
  if (!textureReady) return CompositorHdrFallback.awaitTexture;
  if (!textureOn) return CompositorHdrFallback.textureRefused;
  return null;
}

/// HDR 输出里图形（字幕 / 弹幕）白的亮度：BT.2408 graphics white，也是 libplacebo
/// 的 `PL_COLOR_SDR_WHITE` 与 mpv `sub-hdr-peak` 的默认值——mpv 自己画字幕时就把它
/// 放在这个亮度，片源里的参考白（漫散白）也在这里。
const double kHdrGraphicsWhiteNits = 203;

/// 叠在 HDR 视频上的 Flutter 图形层（字幕 / 弹幕）该乘的**线性**亮度系数。
///
/// HDR 输出时视频与界面各有一个亮度基准：mpv 把片源参考白放在
/// [kHdrGraphicsWhiteNits]，而 Flutter 界面的白落在用户的「SDR 内容亮度」
/// （[HdrDisplayInfo.sdrWhiteNits]，常见 200～480 尼特）。不归一时字幕比画面里的白亮出
/// 一截、像一层贴上去的发光白（用户 2026-10-05 报「HDR 下字幕颜色怪怪的」，实测该机
/// SDR 白 280 尼特；BUG-2951）。归一后与 mpv 原生字幕同一亮度。
///
/// 只在 HDR 输出激活且显示器真处于 HDR 时 < 1：SDR 输出 / SDR 显示器上视频与 Flutter
/// 同在 SDR 基准里，无需换算。SDR 白低于 203 时界面无法更亮，取 1。
double hdrGraphicsWhiteScale({
  required bool outputActive,
  required HdrDisplayInfo display,
}) {
  if (!outputActive || !display.isHdr || display.sdrWhiteNits <= 0) return 1;
  final double scale = kHdrGraphicsWhiteNits / display.sdrWhiteNits;
  return scale >= 1 ? 1 : scale;
}

/// 线性亮度系数 → sRGB 编码域的乘数。
///
/// Flutter 在编码域混色，所以要让纯白落在 `scale` 倍线性亮度，编码值得是
/// sRGB OETF(scale)；其余颜色按幂律近似同比。
double hdrGraphicsEncodedGain(double linearScale) {
  if (linearScale >= 1) return 1;
  if (linearScale <= 0) return 0;
  if (linearScale <= 0.0031308) return 12.92 * linearScale;
  return 1.055 * math.pow(linearScale, 1 / 2.4) - 0.055;
}

/// 把 [child]（字幕 / 弹幕这类画在视频平面上的图形）的亮度按 [linearScale] 压到 HDR
/// 图形白（[hdrGraphicsWhiteScale]）。系数为 1 时不套滤镜（不引入 saveLayer）；进出
/// HDR 输出时子树经 [GlobalKey] 换父节点，字幕层的 State（悬停 / 选词光标 / 拖拽）不重建。
class HdrGraphicsWhiteLevel extends StatefulWidget {
  const HdrGraphicsWhiteLevel({
    super.key,
    required this.linearScale,
    required this.child,
  });

  final double linearScale;
  final Widget child;

  @override
  State<HdrGraphicsWhiteLevel> createState() => _HdrGraphicsWhiteLevelState();
}

class _HdrGraphicsWhiteLevelState extends State<HdrGraphicsWhiteLevel> {
  final GlobalKey _subtreeKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final Widget subtree = KeyedSubtree(key: _subtreeKey, child: widget.child);
    final double gain = hdrGraphicsEncodedGain(widget.linearScale);
    if (gain >= 1) return subtree;
    return ColorFiltered(
      colorFilter: ColorFilter.matrix(<double>[
        gain, 0, 0, 0, 0, //
        0, gain, 0, 0, 0, //
        0, 0, gain, 0, 0, //
        0, 0, 0, 1, 0, //
      ]),
      child: subtree,
    );
  }
}

/// `app.fushi/hdr_output` 通道：runner 侧显示器 HDR 查询与合成器 HDR 开关的 Dart 面。
///
/// 非 Windows 平台一切调用都是 no-op。[channel] 可注入以便单测。
class HdrOutputChannel {
  HdrOutputChannel({MethodChannel? channel, bool? isWindows})
    : _channel = channel ?? FushiChannels.hdrOutput,
      _isWindows = isWindows ?? Platform.isWindows {
    if (_isWindows) {
      _channel.setMethodCallHandler(_handleNativeCall);
    }
  }

  final MethodChannel _channel;
  final bool _isWindows;

  /// 显示器状态变化（`WM_DISPLAYCHANGE`：切 HDR、换显示器、改分辨率；HDR 输出开着时
  /// 主窗重新激活也算——「SDR 内容亮度」滑块改了不发任何窗口消息）。
  VoidCallback? onDisplayChanged;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onDisplayChanged') {
      onDisplayChanged?.call();
    }
    return null;
  }

  /// 引擎是否带合成器内 HDR 输出（打过 `ci/patches/flutter-engine` 补丁、导出了
  /// `FlutterDesktopViewSetHdrOutput`）。原版引擎 / 非 Windows 恒 false。
  Future<bool> compositorHdrSupported() async {
    if (!_isWindows) return false;
    try {
      return await _channel.invokeMethod<bool>('compositorHdrSupported') ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 开 / 关 Flutter 自己交换链的 HDR 输出（FP16 scRGB）。[sdrWhiteNits] 是显示器
  /// 的「SDR 内容亮度」，UI 的白按它显示。返回调用后 HDR 输出是否开着（关闭或
  /// 引擎做不到时为 false）。
  Future<bool> setCompositorHdrOutput({
    required bool enabled,
    required double sdrWhiteNits,
  }) async {
    if (!_isWindows) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'setCompositorHdrOutput',
            <String, Object>{'enabled': enabled, 'sdrWhiteNits': sdrWhiteNits},
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 主窗所在显示器的当前输出色彩空间 / 峰值亮度。
  Future<HdrDisplayInfo> displayInfo() async {
    if (!_isWindows) return HdrDisplayInfo.unknown;
    try {
      final dynamic value = await _channel.invokeMethod<dynamic>('displayInfo');
      if (value is! Map) return HdrDisplayInfo.unknown;
      final Object? cs = value['colorSpace'];
      final Object? lum = value['maxLuminance'];
      final Object? bits = value['bitsPerColor'];
      final Object? white = value['sdrWhiteNits'];
      return HdrDisplayInfo(
        colorSpace: cs is int ? cs : -1,
        maxLuminance: lum is num ? lum.toDouble() : 0,
        bitsPerColor: bits is int ? bits : 0,
        sdrWhiteNits: white is num ? white.toDouble() : 0,
      );
    } on PlatformException {
      return HdrDisplayInfo.unknown;
    } on MissingPluginException {
      return HdrDisplayInfo.unknown;
    }
  }
}

/// 视频播放器的 HDR / 10-bit 输出与杜比视界提示协调器（#5576 Batch 1）。
///
/// 独立持有 `video-params` 订阅、纹理就绪监听、合成器内 HDR 状态与对外通知器，
/// 严格执行「谁订阅谁取消」：
/// - [attachPlayer] 订阅当前 [Player] 的 `videoParams` 流并补判一次快照（换集复用
///   同一 [Player] 时不重挂；切到新 [Player] 时先取消旧订阅与旧纹理等待）；
/// - [detachPlayer] 摘除旧 [Player] 的订阅与纹理监听、必要时释放合成器 HDR 所有权；
/// - [dispose] 取消全部订阅、移除纹理监听、解绑 [HdrOutputChannel.onDisplayChanged]、
///   在仍持有窗口级合成器 HDR 时关回 8-bit，并销毁自身持有的 [ValueNotifier]。
class VideoHdrOutputCoordinator {
  VideoHdrOutputCoordinator({
    required ValueListenable<PlatformVideoController?>? Function()
    textureListenableProvider,
    required bool Function() hasUserTargetPeakOverride,
    required Future<void> Function(Map<String, String> props)
    applyMpvProperties,
    VoidCallback? onCompositorActiveChanged,
    HdrOutputChannel? channel,
    bool? isWindows,
    bool? isApplePlatform,
    bool? isAndroid,
  }) : _textureListenableProvider = textureListenableProvider,
       _hasUserTargetPeakOverride = hasUserTargetPeakOverride,
       _applyMpvProperties = applyMpvProperties,
       _onCompositorActiveChanged = onCompositorActiveChanged,
       _isWindows = isWindows ?? Platform.isWindows,
       _isApplePlatform =
           isApplePlatform ?? (Platform.isMacOS || Platform.isIOS),
       _isAndroid = isAndroid ?? Platform.isAndroid {
    if (channel != null) {
      setOutputChannel(channel);
    }
  }

  final ValueListenable<PlatformVideoController?>? Function()
  _textureListenableProvider;
  final bool Function() _hasUserTargetPeakOverride;
  final Future<void> Function(Map<String, String> props) _applyMpvProperties;
  final VoidCallback? _onCompositorActiveChanged;
  final bool _isWindows;
  final bool _isApplePlatform;
  final bool _isAndroid;

  /// `video-params` 订阅：primaries / gamma 决定片源是否 HDR。
  StreamSubscription<VideoParams>? _videoParamsSub;

  /// 合成器内 HDR 是否激活：视频留在 Flutter 纹理里（FP16 extended sRGB），Flutter
  /// 自己的交换链出 FP16 scRGB（打了 `ci/patches/flutter-engine` 补丁的引擎），界面与
  /// 视频在同一张画布、同一次 present。
  final ValueNotifier<bool> compositorActive = ValueNotifier<bool>(false);

  /// 字幕 / 弹幕层要不要做 HDR 亮度归一（BUG-2951）。
  bool get outputActive => compositorActive.value;

  /// 主窗所在显示器的最近一次 runner 回报（每次重判现读）。页面据它与
  /// [compositorActive] 派生字幕 / 弹幕层的 HDR 亮度系数（[hdrGraphicsWhiteScale]）。
  final ValueNotifier<HdrDisplayInfo> displayInfo =
      ValueNotifier<HdrDisplayInfo>(HdrDisplayInfo.unknown);

  /// 当前片源是 DV Profile 5 且本平台的纹理渲染器不会重整
  /// （[dolbyVisionColorsUnsupported]）。页面据此提示用户，BUG-2691。
  final ValueNotifier<bool> dolbyVisionColorsUnsupportedNotifier =
      ValueNotifier<bool>(false);

  Player? _player;
  VideoHdrOutputMode _mode = VideoHdrOutputMode.auto;
  bool _sourceIsHdr = false;
  bool _sourceIsDolbyVision = false;
  bool _sourceDolbyVisionHint = false;

  /// 已按哪种片源下发 Apple 的 `target-peak`（[resolveTextureHdrTargetPeakProperties]）。
  /// 开片按 SDR 下发并复位；`video-params` 判出 HDR 后改写。与 [_sourceIsHdr] 分开
  /// 记：后者跨文件保留上次判断（Windows HDR 输出用），而开片下发的是 SDR 值。
  bool _appliedTargetPeakSourceHdr = false;
  HdrOutputChannel? _hdrOutputChannel;

  /// 重判串行链：`video-params` 会连发多次（每次解码器重配都发一次），若并发重判，
  /// 在途的进入/退出会被后来者打断。所有重判排进同一条 Future 链顺序执行，每一轮开始时
  /// 重新读状态，状态已一致就直接返回。
  Future<void> _evalChain = Future<void>.value();

  /// 引擎的 HDR 输出按窗口（view）开关，只有一份：外部打开等路径会在旧视频页仍在栈上
  /// 时新建控制器，新控制器进入 HDR 即接管，旧控制器只清自己的位；旧控制器 dispose 时
  /// 只有仍是 owner 才关引擎 HDR，否则会关掉新主人的输出。
  static VideoHdrOutputCoordinator? _compositorOwner;

  /// 最近一次请求引擎开 HDR 的控制器。成功后才有 [_compositorOwner]；从发出请求到纹理
  /// 切好这段时间里，引擎开关已经归请求者——旧控制器在途时被销毁，回滚要先看这里，
  /// 否则会关掉新控制器刚打开、还没登记所有权的 HDR，而新控制器不会再重开。
  static VideoHdrOutputCoordinator? _compositorRequester;

  /// 引擎是否带合成器内 HDR（runner 解析补丁导出符号的结果，进程内不变，缓存）。
  static bool? _compositorHdrSupported;

  /// 视频纹理拒绝切 HDR 的那个 [Player]（纹理与 Player 一一对应）：只对它留在 SDR，
  /// 换片新建 Player 后重新尝试。与 [_compositorHdrSupported] 分开——那是**引擎**能力，
  /// 进程内不变；纹理失败只说明这一路输出做不到，不能把整个进程记成「不支持」。
  Player? _compositorTextureRefusedFor;

  /// 正在等纹理就绪的那个 [Player] 与挂上的监听：同一 Player 只挂一个等待，
  /// 到位 / 换片 / 销毁时统一摘除。
  Player? _compositorTextureAwaitedFor;
  ValueListenable<PlatformVideoController?>? _textureReadyListenable;
  VoidCallback? _textureReadyListener;

  /// 合成器内 HDR 当前下发给引擎 / 纹理 / mpv 的亮度参数；显示器变化时重下发。
  CompositorHdrTarget? _compositorTarget;

  bool _disposed = false;

  /// 最近一次 `video-params` 判出的片源是否 HDR。
  bool get sourceIsHdr => _sourceIsHdr;

  /// 调用方声明的服务器元数据 DV P5 提示（Android 强制软解用）。
  bool get sourceDolbyVisionHint => _sourceDolbyVisionHint;

  /// 当前已下发给 Apple 纹理路径的 `target-peak` 是否按 HDR 片源配置。
  bool get appliedTargetPeakSourceHdr => _appliedTargetPeakSourceHdr;

  /// 当前是否持有活跃的 `video-params` 订阅。
  bool get hasVideoParamsSubscription => _videoParamsSub != null;

  /// 测试可见：当前是否挂着等待纹理就绪的监听。
  @visibleForTesting
  bool get debugHasTextureReadyListener => _textureReadyListener != null;

  /// 测试可见：等待当前串行重判链排空。
  @visibleForTesting
  Future<void> get debugEvalIdle => _evalChain;

  /// 测试可见：清空进程级静态状态（仅用于隔离单测用例）。
  @visibleForTesting
  static void debugResetProcessStateForTesting() {
    _compositorOwner = null;
    _compositorRequester = null;
    _compositorHdrSupported = null;
  }

  HdrOutputChannel get _hdrChannel {
    return _hdrOutputChannel ??= HdrOutputChannel(isWindows: _isWindows)
      ..onDisplayChanged = _handleDisplayChanged;
  }

  void _handleDisplayChanged() {
    if (_disposed) return;
    unawaited(_evaluateHdrOutput());
  }

  /// 注入通道（单测 / 宿主替换用；必须在任何重判之前调用）。
  void setOutputChannel(HdrOutputChannel channel) {
    final HdrOutputChannel? previous = _hdrOutputChannel;
    if (previous != null && !identical(previous, channel)) {
      previous.onDisplayChanged = null;
    }
    _hdrOutputChannel = channel;
    if (!_disposed) {
      channel.onDisplayChanged = _handleDisplayChanged;
    }
  }

  /// 页面把用户设置交进来；变化时当场重判，不重建播放器。
  void configureMode(VideoHdrOutputMode mode) {
    if (_disposed || mode == _mode) return;
    _mode = mode;
    unawaited(_evaluateHdrOutput());
  }

  /// 调用方（远端播放）按服务器元数据声明片源是否 DV P5 类；每次开片前设一次
  /// （本地文件传 false），在 `video-params` 到位时与 libmpv 的判断取或。
  void setSourceDolbyVisionHint(bool value) {
    _sourceDolbyVisionHint = value;
  }

  /// 新一次 [VideoPlayerController.load] 开始下发 mpv 配置前调用：
  /// 片源动态范围此时还未知，按 SDR 下发，待 `video-params` 到位后再改写。
  void resetTargetPeakForNewLoad() {
    _appliedTargetPeakSourceHdr = false;
  }

  /// 绑定 [player] 并确保 `video-params` 订阅到位（换集复用同一 [Player] 时只挂
  /// 一次；换新 [Player] 时先取消旧订阅与旧纹理等待）。media_kit 的流是广播流，
  /// 订阅后立刻拿当前快照补判一次（快照为空时 [_onVideoParams] 自己会忽略）。
  void attachPlayer(Player player) {
    if (_disposed) return;
    final bool playerChanged = !identical(_player, player);
    if (playerChanged) {
      unawaited(_videoParamsSub?.cancel());
      _videoParamsSub = null;
      _clearTextureReadyWaiter();
      _compositorTextureRefusedFor = null;
      _compositorTarget = null;
      _player = player;
      _videoParamsSub = player.stream.videoParams.listen(_onVideoParams);
    }
    _onVideoParams(player.state.videoParams);
    if (playerChanged &&
        _isWindows &&
        (_mode == VideoHdrOutputMode.always ||
            _sourceIsHdr ||
            compositorActive.value)) {
      unawaited(_evaluateHdrOutput());
    }
  }

  /// 解除与当前 [Player] 的绑定（放句柄 / 销毁前调用）：取消 `video-params` 订阅、
  /// 摘除纹理等待监听，并退出不再归属任何纹理的合成器 HDR。
  void detachPlayer() {
    unawaited(_videoParamsSub?.cancel());
    _videoParamsSub = null;
    _clearTextureReadyWaiter();
    _player = null;
    _compositorTextureRefusedFor = null;
    _compositorTarget = null;
    if (!_disposed && compositorActive.value) {
      compositorActive.value = false;
      _onCompositorActiveChanged?.call();
    }
    _releaseEngineOwnershipIfHeld();
  }

  /// 释放全部订阅、监听、通道回调与 [ValueNotifier]（幂等）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(_videoParamsSub?.cancel());
    _videoParamsSub = null;
    _clearTextureReadyWaiter();
    _player = null;
    _compositorTextureRefusedFor = null;
    _compositorTarget = null;
    _hdrOutputChannel?.onDisplayChanged = null;
    // 合成器内 HDR：纹理随 Player 一起释放，只需把引擎的 HDR 输出关回 8-bit。
    // （`_disposed = true` 且 `_player = null`，排队中的重判到点后直接返回。）
    if (compositorActive.value) {
      compositorActive.value = false;
    }
    _releaseEngineOwnershipIfHeld();
    compositorActive.dispose();
    displayInfo.dispose();
    dolbyVisionColorsUnsupportedNotifier.dispose();
  }

  void _releaseEngineOwnershipIfHeld() {
    if (!identical(_compositorOwner, this)) return;
    _compositorOwner = null;
    final HdrOutputChannel? channel = _hdrOutputChannel;
    if (channel != null) {
      unawaited(
        channel.setCompositorHdrOutput(
          enabled: false,
          sdrWhiteNits: kScRgbWhiteNits,
        ),
      );
    }
  }

  void _onVideoParams(VideoParams params) {
    if (_disposed) return;
    // 卸载 / 未知时 primaries 为 null：保持上次判断，等下一个文件的参数到位。
    if (params.primaries == null) return;
    final bool hdr = isHdrVideoParams(
      primaries: params.primaries,
      gamma: params.gamma,
    );
    // 新版 libmpv（Windows）会报 colormatrix=dolbyvision；mac / iOS 的 0.36 与
    // Android 的构建不报，只能靠调用方给的服务器元数据（[setSourceDolbyVisionHint]）。
    // 只用于提示位：HDR 输出判据不看 DV（纹理路径自己重整）。
    final bool dolbyVision =
        requiresDolbyVisionReshape(params.colormatrix) ||
        _sourceDolbyVisionHint;
    // Apple：HDR 片源的映射白点对齐系统播放器（每个文件都要判，不看 unchanged）。
    unawaited(_syncHdrTargetPeak(hdr || dolbyVision));
    final bool unchanged =
        hdr == _sourceIsHdr && dolbyVision == _sourceIsDolbyVision;
    _sourceIsHdr = hdr;
    _sourceIsDolbyVision = dolbyVision;
    // 提示位所有平台都要算（非 Windows 的重判会直接返回）。
    _refreshDolbyVisionColorsUnsupported();
    if (unchanged) return;
    debugPrint(
      '[hdr] params primaries=${params.primaries} '
      'gamma=${params.gamma} matrix=${params.colormatrix} hdr=$hdr '
      'dolbyVision=$dolbyVision',
    );
    unawaited(_evaluateHdrOutput());
  }

  /// 按片源动态范围改写 Apple 的 `target-peak`（[resolveTextureHdrTargetPeakProperties]），
  /// 与已下发的一致时不动。用户在 mpv.conf 里自己写了 `target-peak` 的以它为准。
  Future<void> _syncHdrTargetPeak(bool sourceHdr) async {
    if (_disposed || sourceHdr == _appliedTargetPeakSourceHdr) return;
    _appliedTargetPeakSourceHdr = sourceHdr;
    final Map<String, String> props = resolveTextureHdrTargetPeakProperties(
      sourceHdr: sourceHdr,
      isApplePlatform: _isApplePlatform,
    );
    if (props.isEmpty) return;
    if (_hasUserTargetPeakOverride()) return;
    debugPrint('[hdr] apple target-peak sourceHdr=$sourceHdr $props');
    await _applyMpvProperties(props);
  }

  void _refreshDolbyVisionColorsUnsupported() {
    if (_disposed) return;
    dolbyVisionColorsUnsupportedNotifier.value = dolbyVisionColorsUnsupported(
      isWindows: _isWindows,
      isApplePlatform: _isApplePlatform,
      isAndroid: _isAndroid,
      sourceDolbyVision: _sourceIsDolbyVision,
    );
  }

  /// 排队一次重判（串行，见 [_evalChain]）。
  Future<void> _evaluateHdrOutput() {
    if (_disposed) return Future<void>.value();
    final Future<void> next = _evalChain.then((_) => _evaluateHdrOutputNow());
    _evalChain = next.catchError((Object _) {});
    return next;
  }

  Future<void> _evaluateHdrOutputNow() async {
    if (_disposed || !_isWindows) return;
    final Player? player = _player;
    if (player == null) return;
    // 所有模式都现读：auto 用它判要不要输出 HDR，字幕层的 HDR 亮度归一（always 模式在
    // HDR 显示器上同样需要）用它的 SDR 白电平。
    final HdrDisplayInfo display = await _hdrChannel.displayInfo();
    if (_disposed || !identical(_player, player)) return;
    displayInfo.value = display;
    final bool displayHdr = display.isHdr;
    final bool want = shouldUseHdrOutput(
      isWindows: true,
      mode: _mode,
      displayHdr: displayHdr,
      sourceHdr: _sourceIsHdr,
    );
    debugPrint(
      '[hdr] eval mode=${_mode.name} '
      'display=$displayHdr source=$_sourceIsHdr '
      'dolbyVision=$_sourceIsDolbyVision want=$want '
      'compositor=${compositorActive.value}',
    );
    // HDR lives inside Flutter's own swap chain (patched engine). When it cannot
    // be turned on the video simply stays an SDR texture (mpv tone-maps HDR);
    // Dolby Vision is reshaped by the texture renderer either way.
    final bool useCompositor =
        want &&
        !identical(_compositorTextureRefusedFor, player) &&
        await _isCompositorHdrSupported();
    if (_disposed || !identical(_player, player)) return;
    if (useCompositor) {
      await _enterOrUpdateHdrCompositor(player, display);
    } else if (compositorActive.value) {
      await _exitHdrCompositor(player);
    }
  }

  Future<bool> _isCompositorHdrSupported() async {
    return _compositorHdrSupported ??= await _hdrChannel
        .compositorHdrSupported();
  }

  /// 进入（或按新显示器参数重下发）合成器内 HDR：引擎交换链 → 视频纹理 → mpv 目标。
  /// 任何一步做不到就整体撤回、按失败层级记住（[compositorHdrFallback]），留在 SDR。
  Future<void> _enterOrUpdateHdrCompositor(
    Player player,
    HdrDisplayInfo display,
  ) async {
    final CompositorHdrTarget target = compositorHdrTarget(display);
    if (compositorActive.value && target == _compositorTarget) return;
    _compositorRequester = this;
    final bool engineOn = await _hdrChannel.setCompositorHdrOutput(
      enabled: true,
      sdrWhiteNits: target.engineSdrWhiteNits,
    );
    if (_disposed || !identical(_player, player)) {
      if (engineOn) _rollbackAbandonedEngineHdr();
      return;
    }
    final PlatformVideoController? platform =
        _textureListenableProvider()?.value;
    // The texture switches libmpv's render target in the same render-thread
    // step (see PlatformVideoController.setHdrOutput).
    final bool textureOn =
        engineOn &&
        platform != null &&
        await platform.setHdrOutput(
          enabled: true,
          referenceWhiteNits: target.referenceWhiteNits,
          targetPeakNits: target.targetPeakNits,
        );
    if (_disposed || !identical(_player, player)) {
      if (engineOn) _rollbackAbandonedEngineHdr();
      return;
    }
    final CompositorHdrFallback? fallback = compositorHdrFallback(
      engineOn: engineOn,
      textureReady: platform != null,
      textureOn: textureOn,
    );
    if (fallback != null) {
      debugPrint(
        '[hdr-compositor] unavailable (engine=$engineOn '
        'texture=${platform == null ? 'not-ready' : textureOn}); '
        'staying on SDR output',
      );
      if (engineOn) {
        await _hdrChannel.setCompositorHdrOutput(
          enabled: false,
          sdrWhiteNits: kScRgbWhiteNits,
        );
      }
      if (_disposed || !identical(_player, player)) return;
      switch (fallback) {
        case CompositorHdrFallback.engineUnsupported:
          _compositorHdrSupported = false;
        case CompositorHdrFallback.awaitTexture:
          // 引擎交换链刚刚已关回 8-bit：若先前曾激活（例如换新 Player 时纹理尚未就绪），
          // 同步把激活位与所有权清掉，待纹理到位后重新进入。
          if (identical(_compositorOwner, this)) {
            _compositorOwner = null;
          }
          _compositorTarget = null;
          if (compositorActive.value) {
            compositorActive.value = false;
            _onCompositorActiveChanged?.call();
          }
          // 纹理就绪的 listener 负责重判。这里再重判一次只会原样再进来：判据的输入
          // 一个都没变，于是引擎交换链被反复开 / 关直到纹理建好（每轮一次格式切换）。
          _retryCompositorWhenTextureReady(player);
          return;
        case CompositorHdrFallback.textureRefused:
          _compositorTextureRefusedFor = player;
      }
      // 记住失败后重判：判据现在排除了这一路，已激活的 HDR 会被正常退出到 SDR。
      unawaited(_evaluateHdrOutput());
      return;
    }
    final VideoHdrOutputCoordinator? previous = _compositorOwner;
    if (previous != null && !identical(previous, this)) {
      previous._releaseCompositorOwnership();
    }
    _compositorOwner = this;
    _compositorTarget = target;
    compositorActive.value = true;
    _onCompositorActiveChanged?.call();
    debugPrint('[hdr-compositor] enter $target');
  }

  /// 引擎已经打开，但本控制器在途中被销毁 / 换片：没有别的控制器接手时关回 8-bit。
  void _rollbackAbandonedEngineHdr() {
    if (_compositorOwner != null || !identical(_compositorRequester, this)) {
      return;
    }
    unawaited(
      _hdrChannel.setCompositorHdrOutput(
        enabled: false,
        sdrWhiteNits: kScRgbWhiteNits,
      ),
    );
  }

  /// 合成器 HDR 需要视频纹理（[PlatformVideoController]）在手；它还没建好时等它一次，
  /// 到位后重判 HDR 输出。只挂一次、到位即摘，换片 / 销毁时统一由
  /// [_clearTextureReadyWaiter] 摘除。
  void _retryCompositorWhenTextureReady(Player player) {
    final ValueListenable<PlatformVideoController?>? listenable =
        _textureListenableProvider();
    if (_disposed ||
        listenable == null ||
        identical(_compositorTextureAwaitedFor, player)) {
      return;
    }
    _clearTextureReadyWaiter();
    _compositorTextureAwaitedFor = player;
    _textureReadyListenable = listenable;
    void listener() {
      if (listenable.value == null) return;
      _clearTextureReadyWaiter();
      if (!_disposed && identical(_player, player)) {
        unawaited(_evaluateHdrOutput());
      }
    }

    _textureReadyListener = listener;
    listenable.addListener(listener);
  }

  void _clearTextureReadyWaiter() {
    final ValueListenable<PlatformVideoController?>? listenable =
        _textureReadyListenable;
    final VoidCallback? listener = _textureReadyListener;
    if (listenable != null && listener != null) {
      listenable.removeListener(listener);
    }
    _textureReadyListenable = null;
    _textureReadyListener = null;
    _compositorTextureAwaitedFor = null;
  }

  Future<void> _exitHdrCompositor(Player player) async {
    await _textureListenableProvider()?.value?.setHdrOutput(
      enabled: false,
      referenceWhiteNits: kMpvReferenceWhiteNits,
      targetPeakNits: 0,
    );
    if (_disposed || !identical(_player, player)) return;
    compositorActive.value = false;
    _compositorTarget = null;
    _onCompositorActiveChanged?.call();
    if (identical(_compositorOwner, this)) {
      _compositorOwner = null;
      await _hdrChannel.setCompositorHdrOutput(
        enabled: false,
        sdrWhiteNits: kScRgbWhiteNits,
      );
    }
    debugPrint('[hdr-compositor] exit');
  }

  /// 被另一个控制器接管引擎 HDR：只清自己的位，引擎开关归新主人。
  void _releaseCompositorOwnership() {
    if (_disposed) return;
    compositorActive.value = false;
    _compositorTarget = null;
    _onCompositorActiveChanged?.call();
  }
}
