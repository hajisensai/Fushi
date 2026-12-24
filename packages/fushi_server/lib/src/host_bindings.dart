/// 服务端对引擎装配点的一次性接线（与 app 的 `installEngineHostBindings()` 对偶）。
///
/// 复习库与 AnkiConnect 不在这里：见 `server_srs.dart` / `server_ankiconnect.dart`（服务端自己的监听，默认关）。
library;

import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:fushi_asr_onnx_ffi/asr_onnx_ffi.dart';
import 'package:fushi_audio/fushi_audio_core.dart' show AudiobookStorage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/bluray/aacs_stream_decryption.dart';
import 'package:fushi_engine/media/video/bluray/bluray_stream_decryption.dart';
import 'package:fushi_engine/asr/fushi_asr_ffmpeg_backend.dart';
import 'package:fushi_dictionary/fushi_dictionary_core.dart' show FushiDicts;
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart' show OcrSessionFactory;
import 'package:fushi_engine/pdf/pdfium_runtime.dart' show PdfiumInitializer;
import 'package:fushi_engine/media/audio/flac_encoder.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/video_duration_probe.dart'
    show probeVideoDurationMs;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_volume_gate.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_server/src/config/server_config.dart';
import 'package:fushi_ffi_view/native_library.dart';
import 'package:fushi_server/src/ocr_session_factory.dart';
import 'package:fushi_server/src/server_gpu_budget.dart';
import 'package:fushi_server/src/server_log.dart';
import 'package:fushi_server/src/server_paths.dart';
import 'package:fushi_server/src/server_pdfium.dart';
import 'package:fushi_cli/cli_output.dart';

/// 服务端这一侧的引擎装配：每个钩子都要在这里明说（接了 / 不适用），新增钩子时这里编不过。
EngineHostBindings serverEngineHostBindings({
  required ServerConfig config,
  required ServerPaths paths,
  required EngineLogSink log,
}) {
  // ORT：配置显式路径 > bundle/lib 随包（CI 放的 CPU 版；换 CUDA 版只需替换文件或
  // 在配置里指到 GPU 版路径）> asr_onnx_ffi 自己的候选（ASR_ONNXRUNTIME_LIB / 同级 / 裸名）。
  final String? ortPath = resolveOrtLibraryPath(config);
  return EngineHostBindings(
    log: log,
    paths: paths,
    videoMetadataProviderDisplayName: const HostNotApplicable(
      '无头服务端不渲染来源 chip：用不翻译的品牌名',
    ),
    evictImageCacheForFile: const HostNotApplicable('无头进程没有图片缓存'),
    releaseImageCacheBeforeDelete: const HostNotApplicable('无头进程没有图片缓存'),
    // 删 / 覆盖词典目录前释放映射（BUG-1756），与 app 的装配一致。
    withDictionaryMappingsReleased:
        const HostProvided<DictionaryMappingsReleasedScope>(
          FushiDicts.withMappingsReleased,
        ),
    ffmpegPlatformBackend: const HostNotApplicable('服务端没有进程内 ffmpeg：走系统 CLI'),
    // ffmpeg / ffprobe：配置文件路径装进引擎的显式覆盖（优先于 FUSHI_FFMPEG 与 PATH，
    // 语义同环境变量覆盖：不做捆绑回退、跑不起来如实抛）。后端选择是进程级单例，所以它
    // 随引擎装配一起、先于首个 resolveFfmpegBackend() 装好。
    ffmpegPathOverride: _configuredPath(config.ffmpegPath, 'ffmpeg'),
    ffprobePathOverride: _configuredPath(config.ffprobePath, 'ffprobe'),
    ffmpegRemoteInputRoute: const HostNotApplicable('服务端没有在线视频源的本机中继：远端输入直连'),
    // 服务端不受商店合规门约束（iOS 上没有服务端）。
    blurayStreamDecryption: const HostProvided<BlurayStreamDecryptionFactory>(
      createAacsStreamDecryption,
    ),
    // PDF（导入 / 栅格化 / 文本层）在引擎里，服务端只交 PDFium 的加载（bundle/lib 里的那份）。
    pdfium: const HostProvided<PdfiumInitializer>(initServerPdfium),
    // 漫画 OCR 整卷任务的后台 isolate：FFI ONNX Runtime 工厂 + ORT 库路径引导。
    ocrSessionFactory: const HostProvided<OcrSessionFactory Function()>(
      buildServerOcrSessionFactory,
    ),
    ocrIsolateBootstrap: HostProvided<OcrIsolateBootstrapBinding>(
      OcrIsolateBootstrapBinding(serverOcrIsolateBootstrap, ortPath),
    ),
    platformSystemProxyReader:
        const HostNotApplicable<PlatformSystemProxyReader>(
          '服务端只跑在桌面三平台，引擎自己有原生的系统代理读取',
        ),
    mangaAudioVolumeGate: const HostNotApplicable<MangaAudioVolumeGate>(
      '服务端没有漫画有声的标注 / 生成 / 导入任务：没有人会占着一卷，就地更新时只按卷排队',
    ),
  );
}

HostSlot<String> _configuredPath(String? configured, String tool) =>
    configured == null
    ? HostNotApplicable<String>('配置里没写 $tool 路径：按 FUSHI_FFMPEG 与 PATH 解析')
    : HostProvided<String>(configured);

/// 装本进程这一次运行的引擎装配与别的包的装配点；返回装进去的那份，运行收尾时交给
/// [uninstallEngine]（与安装成对：一次 CLI 运行一份数据根 / 日志）。
EngineHostBindings installServerHostBindings({
  required ServerConfig config,
  required ServerPaths paths,
  required ServerLog log,
}) {
  final EngineHostBindings bindings = serverEngineHostBindings(
    config: config,
    paths: paths,
    log: log,
  );
  installEngine(bindings);
  fushiDebugPrint = (String? message, {int? wrapWidth}) => log.debug(message);
  // 有声书持久目录 `<documents>/audiobooks/<hash>/`（与库服务的 audioDatabaseRoot 同根）。
  // 不装的话代下载的有声书在对齐落盘时抛 StateError（`AudiobookStorage` 的单一解析点）。
  AudiobookStorage.documentsRootResolver = () async => paths.documents;
  // 有声书音频时长探测（app 装的是 just_audio）：多个音频文件 + 一份单时间轴字幕时，
  // 导入 / 重扫靠它把 cue 分到各文件（BUG-4279）。走同一个 ffprobe；探不出返回 0，
  // 引擎据此不切、cue 留在第 0 个文件并记诊断。
  AudiobookStorage.audioDurationProbeMs = (String path) async =>
      await probeVideoDurationMs(path) ?? 0;
  // AIFF 有声书落盘转 FLAC（Android 播放器不认 AIFF）。
  installAudiobookFlacTranscoder();
  // ASR 的 isolate 引导用同一个 ORT 库路径（OCR 那份在引擎装配里）。
  serverOrtLibraryPath = switch (bindings.ocrIsolateBootstrap) {
    HostProvided<OcrIsolateBootstrapBinding>(
      :final OcrIsolateBootstrapBinding value,
    ) =>
      value.argument as String?,
    _ => null,
  };
  // ASR（asr_core）的三个装配点：数据根 / 出站 HTTP / 日志。
  asr.asrSupportRootResolver = () async => paths.support;
  asr.asrHttpClientFactory = ({Duration? connectionTimeout}) =>
      createAppHttpClient(connectionTimeout: connectionTimeout);
  asr.asrLogSink = (String line) => log.debug(line);
  return bindings;
}

/// 服务端 ASR 的 ONNX 工厂（顶层函数，供 isolate 后端）。
///
/// 外包一层 [ServerGpuBudgetOnnxFactory]：FFI 后端查不到显存预算，不补的话带显存
/// 门槛的包（日语视频 Parakeet）有 N 卡也只会规划成 CPU int8（见 server_gpu_budget.dart）。
asr.OnnxSessionFactory buildServerAsrOnnxFactory() =>
    ServerGpuBudgetOnnxFactory(
      FfiOnnxSessionFactory(
        logName: asr.kAsrLogName,
        libraryPathOverride: serverOrtLibraryPath,
      ),
    );

/// 启动前校验配置里的 ffmpeg / ffprobe 路径存在（存在性而已：能不能跑由引擎的
/// 显式覆盖分支如实报错）。返回第一条问题；都没问题返回 null。
Future<String?> validateFfmpeg(ServerConfig config) async {
  for (final (String label, String? configured) in <(String, String?)>[
    ('ffmpeg', config.ffmpegPath),
    ('ffprobe', config.ffprobePath),
  ]) {
    if (configured == null || configured.trim().isEmpty) continue;
    if (!await File(configured.trim()).exists()) {
      return tr(
        '$label 路径不存在: $configured',
        '$label path does not exist: $configured',
      );
    }
  }
  return null;
}

/// ASR 后台 isolate 引导：把 ORT 库路径带进 isolate（顶层变量不跨 isolate）。
void serverAsrIsolateBootstrap(Object arg) {
  if (arg is String && arg.isNotEmpty) serverOrtLibraryPath = arg;
}

/// 与 app 的 `createAsrTranscriptionService()` 对偶：同一个 asr_core 服务，
/// 后端换成 FFI ORT + 引擎 ffmpeg 转接。
///
/// [audioProfile] 由调用方按素材给：有声书 / 纯音频是干净朗读（默认，能量门限
/// 够用且免掉每 32 ms 一次 ONNX 前向），视频是 `mixedAudio`（Parakeet + 滑窗）。
/// 缺省值与 app 那边一致——同一份算法在两端跑出不同行为比慢一点糟得多。
asr.AsrTranscriptionService createServerAsrTranscriptionService({
  asr.AsrAudioProfile audioProfile = asr.AsrAudioProfile.cleanSpeech,
}) => asr.AsrTranscriptionService(
  audioProfile: audioProfile,
  backend: asr.AsrIsolateBackend(
    buildFactory: buildServerAsrOnnxFactory,
    bootstrap: serverAsrIsolateBootstrap,
    bootstrapArg: serverOrtLibraryPath ?? '',
  ),
  pcm: asr.FfmpegAsrPcmSource(backend: const FushiAsrFfmpegBackend()),
);

/// 视频字幕管线挑识别器的服务端装配（与 app 的 `resolveAppVideoSubtitleRecognizer`
/// 对偶）：ASR 服务工厂是 [createServerAsrTranscriptionService]，子进程走引擎默认的
/// `HelperProcessRegistry`。[mossCliPath] / [mossModelPath] 指向本机已有的
/// audio.cpp CLI 与 GGUF 时跳过下载目录（`subgen --moss-cli/--moss-model`）。
Future<VideoSubtitleRecognizerChoice> resolveServerVideoSubtitleRecognizer({
  required VideoSubtitleSegmenterMode mode,
  MossBackendPreference mossBackend = MossBackendPreference.auto,
  asr.AsrAccelerationPreference preference = asr.AsrAccelerationPreference.auto,
  String? mossCliPath,
  String? mossModelPath,
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
}) => resolveVideoSubtitleRecognizer(
  mode: mode,
  mossBackend: mossBackend,
  language: language,
  serviceFactory: (asr.AsrAudioProfile profile) =>
      createServerAsrTranscriptionService(audioProfile: profile),
  preference: preference,
  mossCliPath: mossCliPath,
  mossModelPath: mossModelPath,
);

/// 配置显式路径优先；否则 bundle 布局里找随包的 onnxruntime；都没有返回 null
/// （交给 asr_onnx_ffi 的候选链）。
String? resolveOrtLibraryPath(ServerConfig config) {
  final String? configured = config.ortLibraryPath;
  if (configured != null && configured.trim().isNotEmpty) {
    return configured.trim();
  }
  return NativeLibraryLoader.locateBundled(onnxRuntimeLibraryName());
}

/// 各平台 onnxruntime 裸库名（与 asr_onnx_ffi 的 `OrtRuntime.defaultLibraryFileName` 同）。
String onnxRuntimeLibraryName() {
  if (Platform.isWindows) return 'onnxruntime.dll';
  if (Platform.isMacOS) return 'libonnxruntime.dylib';
  return 'libonnxruntime.so';
}
