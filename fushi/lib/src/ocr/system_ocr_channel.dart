/// 系统自带 OCR 的平台能力面。
///
/// 存在的理由是用户那句「安装后不用下载模型也能用」：模型由**系统**保管而不是
/// 由我们打进包里（Android 走 unbundled ML Kit，模型住在 Google Play 服务、多个
/// app 共享，安装时由 manifest 的 DEPENDENCIES meta-data 触发取下；Apple Vision /
/// Windows.Media.Ocr 本来就是系统组件）。一个字节都不上传。
///
/// 反过来说，这条路依赖系统组件到位。**不到位时不许静默**：Android 侧把 ML Kit 的
/// UNAVAILABLE 单独报成 `MODEL_UNAVAILABLE`，这里映射成
/// [SystemOcrUnavailableException]，与真正的识别失败分开——两者合成一类的话，
/// 用户看到「识别失败」会去怀疑图片，而实际该做的是等模型下完或换引擎。
///
/// **别把它当主力**。这些通用识别器是冲着横排印刷体去的，对漫画的竖排气泡和
/// 手写拟声词明显不如 manga-ocr；它在这里的定位是「零成本兜底档」——没下模型、
/// 又不想上传 Lens 的时候还有得用。UI 上必须如实这么说，把它吹成主力就是骗人。
///
/// 平台侧只需回答两件事：本机能不能用（[SystemOcrPlatform.isAvailable]），以及
/// 给一张图返回若干条文本行（[SystemOcrPlatform.recognize]）。行的分组、竖排
/// 判定和 [MokuroBlock] 组装留在 Dart 侧，四个平台因此只需实现最薄的一层。
library;

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:fushi_platform/fushi_channels.dart';

/// 行里的一段（平台的「词」，Windows OCR 对日文常常逐字）：在 [SystemOcrTextLine.text]
/// 里的位置（UTF-16 码元）+ 它自己的框（送检图像素）。
class SystemOcrTextSegment {
  const SystemOcrTextSegment({
    required this.start,
    required this.length,
    required this.rect,
  });

  /// 在行文本里的起点（UTF-16 码元下标）。
  final int start;

  /// 码元数。
  final int length;

  final Rect rect;

  int get end => start + length;

  @override
  String toString() => 'SystemOcrTextSegment($start+$length, $rect)';
}

/// 平台识别出的一条文本行，坐标是**送检图的像素坐标**。
class SystemOcrTextLine {
  const SystemOcrTextLine({
    required this.text,
    required this.rect,
    required this.isVertical,
    this.tile,
    this.segments = const <SystemOcrTextSegment>[],
  });

  final String text;

  /// 该行在原图中的包围盒（像素）。
  final Rect rect;

  /// 平台判定的竖排。平台不给这个信息时由 Dart 侧按包围盒长宽比推断。
  final bool isVertical;

  /// 产出该行的切片下标（对应 [SystemOcrPlatform.recognize] 的 `tiles`）。
  /// 整页识别（没切、或平台忽略了切片请求）时为 null。
  final int? tile;

  /// 平台给的词框（按行内顺序、互不重叠地覆盖 [text] 的一部分）。空 = 平台只给
  /// 行框（点字时按字数等分行框估计）。Windows OCR 给（BUG-4367）；Apple 截屏识字、
  /// 本机模型与 Google Lens 的截屏识字给逐字框（BUG-4069）。
  final List<SystemOcrTextSegment> segments;

  @override
  String toString() =>
      'SystemOcrTextLine($text, $rect, vertical: $isVertical, tile: $tile)';
}

/// 一次识别的结果。
class SystemOcrPageResult {
  const SystemOcrPageResult({
    required this.lines,
    required this.imageWidth,
    required this.imageHeight,
    this.recognizedWidth,
    this.recognizedHeight,
    this.maxImageDimension,
  });

  final List<SystemOcrTextLine> lines;

  /// 送检图尺寸；坐标换算的分母，缺了它没法映射回页图。
  final int imageWidth;
  final int imageHeight;

  /// 实际送进识别器的位图尺寸（Windows：超过 [maxImageDimension] 时被等比缩小）。
  /// 平台不报时为 null。只用于诊断日志（BUG-4367）。
  final int? recognizedWidth;
  final int? recognizedHeight;

  /// 识别器的最大边长（Windows `OcrEngine.MaxImageDimension`）；平台不报时为 null。
  final int? maxImageDimension;

  bool get isEmpty => lines.isEmpty;
}

/// [SystemOcrUnavailableException.reason]：模型没就绪（Android 的 ML Kit 模型还没由
/// Play 服务取下）。只有这一种该带用户去下载模型（BUG-2906）。
const String kSystemOcrModelUnavailableReason = 'model_unavailable';

/// [SystemOcrUnavailableException.reason]：系统没装这门语言的识别器（Windows OCR
/// 按语言随语言包安装，没装日语就识别不了日文）。用户要去系统设置里装语言。
const String kSystemOcrLanguageUnavailableReason = 'language_unavailable';

/// 系统 OCR 不可用时的原因（直接抛给上层做人话提示）。
class SystemOcrUnavailableException implements Exception {
  const SystemOcrUnavailableException(this.reason);

  final String reason;

  @override
  String toString() => 'SystemOcrUnavailableException($reason)';
}

/// 平台能力接口。测试注 fake，生产走 [MethodChannelSystemOcr]。
abstract interface class SystemOcrPlatform {
  /// 本机是否具备系统 OCR。
  ///
  /// 这个答案会被缓存到一次能力探测里，所以平台侧要能便宜地回答——不要在这里
  /// 做真识别，也不要触发任何按需下载。
  Future<bool> isAvailable();

  /// 识别一张图。[language] 是 BCP-47 主子标签（`ja`/`en`/`zh`…）。
  ///
  /// [tiles] 是可选的切片（整页像素坐标，见 `ocr_page_tiling.dart`）：平台逐片
  /// 识别，回传的行仍是整页坐标，并用 [SystemOcrTextLine.tile] 标明出自哪片。
  /// 平台可以忽略它（整页识别、行不带下标）——调用方的跨片合并对这种结果是
  /// 恒等的。
  Future<SystemOcrPageResult> recognize(
    Uint8List imageBytes, {
    required String language,
    List<Rect> tiles = const <Rect>[],
  });
}

/// 平台能力的可选扩展：直接识别一整块**不透明** RGBA 像素（`width * height * 4` 字节，
/// 行优先紧排），不经 PNG / JPEG 编码与平台解码（视频暂停 OCR 的播放器截帧）。语义同
/// [SystemOcrPlatform.recognize]：[tiles] 是这块像素坐标里的切片，回传坐标也是这块像素的。
abstract interface class SystemOcrPixelPlatform implements SystemOcrPlatform {
  Future<SystemOcrPageResult> recognizePixels(
    Uint8List rgba, {
    required int width,
    required int height,
    required String language,
    List<Rect> tiles = const <Rect>[],
  });
}

/// 系统 OCR 模型的就绪状态（BUG-2906）。
///
/// 只有 Android 会出现「未就绪」：ML Kit 模型由 Google Play 服务保管，安装时的
/// 顺手下载不保证真取到。其它平台的系统 OCR 是系统组件，恒 [ready]。
///
/// Play 服务的问题按 `ConnectionResult` 码分开（BUG-4199，见
/// [systemOcrStatusForConnectionResult]）：以前合成「可修 / 不可修」两档，Play 服务
/// 已是最新的用户也只能看到「缺失、被停用或版本过旧」、被带去一个说「已是最新」的
/// 商店页。
enum SystemOcrModelStatus {
  /// 模型在，可以识别。
  ready,

  /// Play 服务在，但还没取下这门语言的模型：可以立即请它下载。
  missing,

  /// 本机没装 Play 服务（`SERVICE_MISSING`）。
  playServicesMissing,

  /// Play 服务被停用（`SERVICE_DISABLED`）：要去它的应用设置里启用。
  playServicesDisabled,

  /// Play 服务版本低于本库要求（`SERVICE_VERSION_UPDATE_REQUIRED`）。
  playServicesUpdateRequired,

  /// Play 服务正在更新（`SERVICE_UPDATING`）：等它更新完再查。
  playServicesUpdating,

  /// 装着的 Play 服务不是正版 / 已损坏（`SERVICE_INVALID`）。
  playServicesInvalid,

  /// 其它让 Play 服务用不了的情况：系统 OCR 在这台设备上用不了。
  playServicesUnavailable;

  /// 这台设备**根本没有可用的 Play 服务**（没装 / 非正版或已损坏 / 其它用不了），
  /// 不是「装着但停用 / 版本旧 / 正在更新」这类用户点一下就能修好的情况。
  ///
  /// 自动选引擎据此跳过系统 OCR（BUG-4705）：Android 的 ML Kit 文字识别是 Play
  /// 服务里的动态模块，这类设备上每一页都必然失败，自动档不该替用户选一个注定
  /// 失败的引擎。手动选仍然允许——选中后由引导弹窗说明原因。
  bool get playServicesAbsent => switch (this) {
    SystemOcrModelStatus.playServicesMissing ||
    SystemOcrModelStatus.playServicesInvalid ||
    SystemOcrModelStatus.playServicesUnavailable => true,
    _ => false,
  };
}

/// `com.google.android.gms.common.ConnectionResult` 里与 Play 服务可用性有关的码。
abstract final class PlayServicesConnectionResult {
  static const int serviceMissing = 1;
  static const int serviceVersionUpdateRequired = 2;
  static const int serviceDisabled = 3;
  static const int serviceInvalid = 9;
  static const int serviceUpdating = 18;
}

/// `isGooglePlayServicesAvailable` 的原始码 → 状态。整个仓库只在这里做这一步映射
/// （BUG-4199）：原生侧只回传原始码，不再自己二分。
SystemOcrModelStatus systemOcrStatusForConnectionResult(int code) =>
    switch (code) {
      PlayServicesConnectionResult.serviceMissing =>
        SystemOcrModelStatus.playServicesMissing,
      PlayServicesConnectionResult.serviceVersionUpdateRequired =>
        SystemOcrModelStatus.playServicesUpdateRequired,
      PlayServicesConnectionResult.serviceDisabled =>
        SystemOcrModelStatus.playServicesDisabled,
      PlayServicesConnectionResult.serviceInvalid =>
        SystemOcrModelStatus.playServicesInvalid,
      PlayServicesConnectionResult.serviceUpdating =>
        SystemOcrModelStatus.playServicesUpdating,
      _ => SystemOcrModelStatus.playServicesUnavailable,
    };

/// Play 服务出问题时原生侧带回的诊断：原始码与两边的版本号，弹窗原样显示，
/// 方便反馈人截图。
class SystemOcrPlayServicesDiagnostics {
  const SystemOcrPlayServicesDiagnostics({
    required this.connectionResult,
    required this.requiredVersionCode,
    this.installedVersionCode,
    this.installedVersionName,
  });

  /// `GoogleApiAvailability.isGooglePlayServicesAvailable` 的原始返回码。
  final int connectionResult;

  /// 本库要求的最低 Play 服务版本（`GOOGLE_PLAY_SERVICES_VERSION_CODE`）。
  final int requiredVersionCode;

  /// 本机 Play 服务 APK 的 versionCode；包管理器查不到该包时为 null。
  final int? installedVersionCode;

  /// 本机 Play 服务 APK 的 versionName（商店页上显示的那个）；查不到该包或
  /// 包没有 versionName 时为 null。
  final String? installedVersionName;

  @override
  bool operator ==(Object other) =>
      other is SystemOcrPlayServicesDiagnostics &&
      other.connectionResult == connectionResult &&
      other.requiredVersionCode == requiredVersionCode &&
      other.installedVersionCode == installedVersionCode &&
      other.installedVersionName == installedVersionName;

  @override
  int get hashCode => Object.hash(
    connectionResult,
    requiredVersionCode,
    installedVersionCode,
    installedVersionName,
  );

  @override
  String toString() =>
      'SystemOcrPlayServicesDiagnostics(code: $connectionResult, '
      'installed: $installedVersionName ($installedVersionCode), '
      'required: $requiredVersionCode)';
}

/// 一次模型状态查询的回答：状态，Play 服务有问题时再加诊断。
class SystemOcrModelReport {
  const SystemOcrModelReport(this.status, {this.playServices});

  final SystemOcrModelStatus status;

  /// 仅 Play 服务有问题时非空。
  final SystemOcrPlayServicesDiagnostics? playServices;

  @override
  bool operator ==(Object other) =>
      other is SystemOcrModelReport &&
      other.status == status &&
      other.playServices == playServices;

  @override
  int get hashCode => Object.hash(status, playServices);

  @override
  String toString() => 'SystemOcrModelReport($status, $playServices)';
}

/// 解析 Android `SystemOcrChannel` 的 `modelStatus` 载荷（也是
/// `PLAY_SERVICES_UNAVAILABLE` 错误的 details）。认不出就返回 null——调用方必须
/// 报错，不能把看不懂的回答当成就绪。
///
/// 字段名是跨语言契约，改这里必须同步改 `SystemOcrChannel.KEY_*`。
SystemOcrModelReport? parseSystemOcrModelReport(Object? raw) {
  if (raw is! Map) return null;
  switch (raw['status']) {
    case 'ready':
      return const SystemOcrModelReport(SystemOcrModelStatus.ready);
    case 'missing':
      return const SystemOcrModelReport(SystemOcrModelStatus.missing);
    case 'play_services_problem':
      final Object? code = raw['connectionResult'];
      final Object? required = raw['requiredVersionCode'];
      if (code is! int || required is! int) return null;
      final Object? installedCode = raw['installedVersionCode'];
      final Object? installedName = raw['installedVersionName'];
      return SystemOcrModelReport(
        systemOcrStatusForConnectionResult(code),
        playServices: SystemOcrPlayServicesDiagnostics(
          connectionResult: code,
          requiredVersionCode: required,
          installedVersionCode: installedCode is int ? installedCode : null,
          installedVersionName: installedName is String ? installedName : null,
        ),
      );
  }
  return null;
}

/// 下载模型时发现 Play 服务有问题（原生 `PLAY_SERVICES_UNAVAILABLE`）：带着与
/// `modelStatus` 同形的报告，弹窗据此切到对应状态，而不是只显示一句错误。
class SystemOcrPlayServicesException implements Exception {
  const SystemOcrPlayServicesException(this.report);

  final SystemOcrModelReport report;

  @override
  String toString() => 'SystemOcrPlayServicesException($report)';
}

/// 系统 OCR 模型的查询与下载——识别报 [SystemOcrUnavailableException] 后，带用户
/// 去把模型配好，而不是只丢一句「没就绪」（BUG-2906）。测试注 fake。
abstract interface class SystemOcrModelSetup {
  /// 查 [language] 的模型是否在本机。只查询，不触发下载。
  Future<SystemOcrModelReport> modelStatus(String language);

  /// 请系统立即下载 [language] 的模型，下完才返回。Play 服务有问题时抛
  /// [SystemOcrPlayServicesException]，其它失败抛 [PlatformException]。
  Future<void> installModel(String language);

  /// 让系统引导用户安装 / 更新 Play 服务（系统对话框 → Play 商店）。修好返回 true。
  Future<bool> resolvePlayServices();

  /// 打开 Play 服务的应用详情页（被停用时去那里启用）。打不开抛 [PlatformException]。
  Future<void> openPlayServicesSettings();
}

/// 生产实现：走平台通道。
class MethodChannelSystemOcr
    implements SystemOcrPixelPlatform, SystemOcrModelSetup {
  const MethodChannelSystemOcr({
    MethodChannel? channel,
    this.screenText = false,
  }) : _channel = channel ?? kSystemOcrChannel;

  final MethodChannel _channel;

  /// 送检图是一整块屏幕截图（桌面应用外截屏识字）：下发 `purpose: screen`。Apple 据此
  /// 走行识别 + 逐字框，不对整屏做文档版面分析（反馈 Eemf0HOZhj / BUG-4069，4K 屏一分钟
  /// 以上才出行框）；其它平台忽略这个字段。
  final bool screenText;

  @override
  Future<bool> isAvailable() async {
    try {
      final bool? ok = await _channel.invokeMethod<bool>('isAvailable');
      return ok ?? false;
    } on MissingPluginException {
      // 这个平台还没实现原生侧——「没有」不是错误，是当前事实。
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<SystemOcrPageResult> recognize(
    Uint8List imageBytes, {
    required String language,
    List<Rect> tiles = const <Rect>[],
  }) => _invokeRecognize(<String, Object?>{
    'bytes': imageBytes,
    'language': language,
    ..._tilesArgument(tiles),
  });

  /// 原生侧收 `pixels`（RGBA）+ `width` / `height` 时跳过解码，直接把像素交给识别器
  /// （Windows SoftwareBitmap / Android Bitmap / Apple CGImage）。
  @override
  Future<SystemOcrPageResult> recognizePixels(
    Uint8List rgba, {
    required int width,
    required int height,
    required String language,
    List<Rect> tiles = const <Rect>[],
  }) {
    if (width <= 0 || height <= 0 || rgba.length != width * height * 4) {
      throw ArgumentError(
        'recognizePixels needs width*height*4 bytes, got ${rgba.length} for '
        '${width}x$height',
      );
    }
    return _invokeRecognize(<String, Object?>{
      'pixels': rgba,
      'width': width,
      'height': height,
      'language': language,
      ..._tilesArgument(tiles),
    });
  }

  Map<String, Object?> _tilesArgument(List<Rect> tiles) => <String, Object?>{
    if (screenText) 'purpose': kSystemOcrScreenPurpose,
    if (tiles.isNotEmpty)
      'tiles': <List<double>>[
        for (final Rect tile in tiles)
          <double>[tile.left, tile.top, tile.right, tile.bottom],
      ],
  };

  Future<SystemOcrPageResult> _invokeRecognize(
    Map<String, Object?> arguments,
  ) async {
    final Map<Object?, Object?>? raw;
    try {
      raw = await _channel.invokeMapMethod<Object?, Object?>(
        'recognize',
        arguments,
      );
    } on PlatformException catch (error) {
      // 模型没就绪（unbundled ML Kit 的模型由 Google Play 服务保管，可能还在下、
      // 或本机压根没有 GMS）不是「这张图识别失败」：调用方据此该提示等待或换引擎，
      // 而不是让用户去怀疑图片。原生侧用 MODEL_UNAVAILABLE 把它单独标出来。
      if (error.code == 'MODEL_UNAVAILABLE') {
        // Apple Vision 没有可经 Google Play 服务下载的独立模型，原生侧报
        // MODEL_UNAVAILABLE 仅表示当前系统版本的 Vision 不支持所选语言（例如
        // macOS < 15 / iOS < 18 的印地语或尼泊尔语 / 梵语）；归到语言不可用，
        // 避免误弹 Android 的 Play 服务配置窗或提示「本机 ONNX 模型未下载」。
        if (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS) {
          throw const SystemOcrUnavailableException(
            kSystemOcrLanguageUnavailableReason,
          );
        }
        throw const SystemOcrUnavailableException(
          kSystemOcrModelUnavailableReason,
        );
      }
      // Windows：该语言的识别器没装（随系统语言包安装），同样不是图片的问题。
      if (error.code == 'LANGUAGE_UNAVAILABLE') {
        throw const SystemOcrUnavailableException(
          kSystemOcrLanguageUnavailableReason,
        );
      }
      rethrow;
    }
    if (raw == null) {
      throw const SystemOcrUnavailableException('empty_response');
    }
    return parseSystemOcrPayload(raw);
  }

  @override
  Future<SystemOcrModelReport> modelStatus(String language) async {
    final Object? raw;
    try {
      raw = await _channel.invokeMethod<Object?>(
        'modelStatus',
        <String, Object?>{'language': language},
      );
    } on MissingPluginException {
      // 只有 Android 实现了它：其它平台的系统 OCR 是系统组件，没有模型可缺。
      return const SystemOcrModelReport(SystemOcrModelStatus.ready);
    }
    final SystemOcrModelReport? report = parseSystemOcrModelReport(raw);
    if (report == null) {
      throw PlatformException(
        code: 'INVALID_STATUS',
        message: 'unknown system OCR model status: $raw',
      );
    }
    return report;
  }

  @override
  Future<void> installModel(String language) async {
    try {
      await _channel.invokeMethod<String>('installModel', <String, Object?>{
        'language': language,
      });
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      if (error.code == 'PLAY_SERVICES_UNAVAILABLE') {
        final SystemOcrModelReport? report = parseSystemOcrModelReport(
          error.details,
        );
        if (report != null) throw SystemOcrPlayServicesException(report);
      }
      rethrow;
    }
  }

  @override
  Future<void> openPlayServicesSettings() async {
    await _channel.invokeMethod<bool>('openPlayServicesSettings');
  }

  @override
  Future<bool> resolvePlayServices() async {
    try {
      return await _channel.invokeMethod<bool>('resolvePlayServices') ?? false;
    } on MissingPluginException {
      return false;
    }
  }
}

/// `recognize` 的 `purpose` 取值：送检图是屏幕截图（见 [MethodChannelSystemOcr.screenText]）。
const String kSystemOcrScreenPurpose = 'screen';

/// 平台通道。原生侧实现同名方法。
const MethodChannel kSystemOcrChannel = FushiChannels.systemOcr;

/// 把平台回传的 Map 解析成 [SystemOcrPageResult]。
///
/// 单独抽成纯函数是为了让四个平台的**契约**有一个可测的落点：原生侧改一个字段
/// 名，这里的测试会立刻红，而不是等到真机上返回一页空结果——那种失败在设备上
/// 看起来和「这页真没字」一模一样。
SystemOcrPageResult parseSystemOcrPayload(Map<Object?, Object?> raw) {
  final int width = _asInt(raw['width']);
  final int height = _asInt(raw['height']);
  if (width <= 0 || height <= 0) {
    throw const SystemOcrUnavailableException('invalid_image_size');
  }
  final Object? rawLines = raw['lines'];
  final List<SystemOcrTextLine> lines = <SystemOcrTextLine>[];
  if (rawLines is List) {
    for (final Object? entry in rawLines) {
      if (entry is! Map) continue;
      final String text = (entry['text'] ?? '').toString();
      if (text.trim().isEmpty) continue;
      final double left = _asDouble(entry['left']);
      final double top = _asDouble(entry['top']);
      final double right = _asDouble(entry['right']);
      final double bottom = _asDouble(entry['bottom']);
      if (right <= left || bottom <= top) continue;
      final Rect rect = Rect.fromLTRB(left, top, right, bottom);
      final Object? vertical = entry['vertical'];
      final Object? tile = entry['tile'];
      lines.add(
        SystemOcrTextLine(
          text: text,
          rect: rect,
          isVertical: vertical is bool
              ? vertical
              : inferSystemOcrVertical(rect),
          tile: tile is num ? tile.toInt() : null,
          segments: _parseSegments(entry['words'], text.length),
        ),
      );
    }
  }
  return SystemOcrPageResult(
    lines: lines,
    imageWidth: width,
    imageHeight: height,
    recognizedWidth: _asOptionalPositiveInt(raw['recognizedWidth']),
    recognizedHeight: _asOptionalPositiveInt(raw['recognizedHeight']),
    maxImageDimension: _asOptionalPositiveInt(raw['maxImageDimension']),
  );
}

/// 行的词框（BUG-4367）。越出行文本、没面积、与前一段重叠或倒序的段丢掉——
/// 剩下的保证按行内顺序、互不重叠，点字定位可以直接按顺序找。
List<SystemOcrTextSegment> _parseSegments(Object? raw, int textLength) {
  if (raw is! List || raw.isEmpty) return const <SystemOcrTextSegment>[];
  final List<SystemOcrTextSegment> out = <SystemOcrTextSegment>[];
  int cursor = 0;
  for (final Object? entry in raw) {
    if (entry is! Map) continue;
    final Object? start = entry['start'];
    final Object? length = entry['length'];
    if (start is! num || length is! num) continue;
    final int s = start.toInt();
    final int n = length.toInt();
    if (s < cursor || n <= 0 || s + n > textLength) continue;
    final double left = _asDouble(entry['left']);
    final double top = _asDouble(entry['top']);
    final double right = _asDouble(entry['right']);
    final double bottom = _asDouble(entry['bottom']);
    if (!(right > left) || !(bottom > top)) continue;
    out.add(
      SystemOcrTextSegment(
        start: s,
        length: n,
        rect: Rect.fromLTRB(left, top, right, bottom),
      ),
    );
    cursor = s + n;
  }
  return out;
}

int? _asOptionalPositiveInt(Object? value) {
  final int parsed = _asInt(value);
  return parsed > 0 ? parsed : null;
}

/// 平台不表态时按包围盒推断竖排：高远大于宽的行就是竖排。漫画气泡里这条
/// 启发式足够准，而且错了也只影响 writing-mode，不影响能不能查词。
///
/// 跨片拼接后的行也走这一条，所以单独抽出来——两处各写一遍就是两套判据。
bool inferSystemOcrVertical(Rect rect) => rect.height > rect.width * 1.6;

int _asInt(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

double _asDouble(Object? value) {
  if (value is double) return value;
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value) ?? 0;
  return 0;
}
