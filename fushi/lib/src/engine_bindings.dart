/// Flutter app 对 `fushi_engine`（以及 fushi_core / fushi_audio）平台装配点的
/// 一次性接线。
///
/// 引擎包不依赖 Flutter，它需要的日志、数据根、ffmpeg 平台后端、图片缓存失效、
/// 调试打印全靠宿主在进程入口装配。与 `installAsrHostBindings()` 同一范式，两者经
/// [installEntryPointHostBindings] 一起装，**每个** Dart entry point（`main`、
/// `popupMain`、`secondScreenMain`、`floatingDictMain`）在 `runApp` 前各调一次——
/// Dart 全局按 isolate 隔离，副 FlutterEngine（Android `:popup` / `:second_screen`
/// 进程）不跑 `main()`，只装在 `main()` 里那些入口就全是未装配的默认值（BUG-4940：
/// `:popup` 的 `enginePaths` 未装，在线 TTS 兜底取缓存目录即抛，app 外查词永远
/// 没有兜底发音）。`flutter_test_config.dart` 也调它，保证测试里的引擎代码拿到
/// 与从前逐字节一致的行为（`AppPaths` 路径、`ErrorLogService` 记录）。
///
/// 一个 isolate 只能装一次（[installEngine] 重复安装即抛）；测试要重装先
/// `resetEngineBindings()`。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart' show RootIsolateToken;
import 'package:fushi/src/utils/net/android_system_proxy.dart';
import 'package:fushi/src/asr_host/asr_host.dart' show installAsrHostBindings;
import 'package:fushi/src/media/audiobook/audiobook_storage_platform.dart';
import 'package:fushi/src/media/audiobook/platform_charset_detector.dart';
import 'package:fushi/src/utils/cover_image.dart';
import 'package:fushi/src/media/video/ffmpeg_kit_backend.dart';
import 'package:fushi/src/models/store_compliance.dart';
import 'package:fushi/src/ocr/gal_lookup_calibration_ocr.dart';
import 'package:fushi/src/ocr/ocr_inference_ort.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show FushiDicts;
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/media/audio/flac_encoder.dart';
import 'package:fushi_engine/media/audiobook/book_text_sections.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_provider_display_name.dart';
import 'package:fushi/src/media/video/metadata/video_metadata_provider_label.dart';
import 'package:fushi/src/utils/net/ffmpeg_relay_route.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart' show OcrSessionFactory;
import 'package:fushi/src/media/manga/manga_panel_model_service.dart';
import 'package:fushi/src/pdf/pdf_engine.dart';
import 'package:fushi_engine/pdf/pdfium_runtime.dart' show PdfiumInitializer;

/// `AppPaths` 静态便捷层 → 引擎 [EnginePaths]。各根逐一委派，区域目录由引擎基类
/// 的 `areaDirectory` 按同一份登记（`StorageArea`）派生，与 `AppPaths.areaDirectory`
/// 逐字节一致。
class AppPathsEngineBridge extends EnginePaths {
  const AppPathsEngineBridge();

  @override
  Future<Directory> documentsRootDirectory() =>
      AppPaths.documentsRootDirectory();

  @override
  Future<Directory> supportRootDirectory() => AppPaths.supportRootDirectory();

  @override
  Future<Directory> tempRootDirectory() => AppPaths.tempRootDirectory();

  @override
  Future<Directory> hostRootDirectory(StorageRootId root) =>
      AppPaths.rootDirectory(root);

  /// iOS：file_picker 把选中文件搬进 `NSTemporaryDirectory()`（容器 `tmp/`，iOS
  /// 把 `TMPDIR` 设成它，即 `systemTempRootDirectory()`）。注意它**不是**
  /// [tempRootDirectory]——path_provider 在 iOS 上给的是 `Library/Caches`。
  /// 新导入的副本已在落库前挪进 [pickedVideoCopiesDirectory]（基类默认项），
  /// `tmp/` 只为回收修复前落库的存量条目。
  ///
  /// iOS「文件」App 收件箱收进来的视频（`<documents>/inbox_imports`，拍板台
  /// nLXhu0d7gV）同理：用户已经把它交给了 Fushi（收件箱随之清空），删库条目时一并回收，
  /// 否则「删了视频还占储存」且用户在「文件」App 里也找不到它。
  @override
  Future<List<Directory>> pickerImportCopyDirectories() async => <Directory>[
    if (Platform.isIOS) systemTempRootDirectory(),
    if (Platform.isIOS) await AppPaths.inboxImportsDirectory(),
    ...await super.pickerImportCopyDirectories(),
  ];
}

/// 写后驱逐：与 `MediaCoverService` 历来的收口同一份双键 evict（裸 FileImage +
/// resizedFileImage），只动这一条路径的条目，不清整表——刮削几百张封面时整表
/// clear 会把书架滚动变成重解码风暴。
Future<void> _evictImageCacheForFile(File file) =>
    evictLocalCoverCache(file.path);

/// 删前释放：与 develop 上 `VideoStorage._evictImageCacheForFile` 逐字同义——
/// 整表 clear 是「锁释放提示」（Windows 上解码器持有的句柄让 delete 失败），
/// 纯存储测试没有 painting binding 时吞掉，不能挡住真正的删除。
Future<void> _releaseImageCacheBeforeDelete(File file) async {
  try {
    final ImageCache imageCache = PaintingBinding.instance.imageCache;
    imageCache.clearLiveImages();
    imageCache.clear();
    await FileImage(file).evict();
  } catch (_) {
    // 见上：缺 binding 只意味着没有缓存可放，不影响删除。
  }
}

FfmpegBackend _platformFfmpegBackend() {
  if (Platform.isAndroid || Platform.isIOS) return const KitFfmpegBackend();
  return const CliFfmpegBackend();
}

/// 进程 / engine 入口的宿主装配：确认本进程锁着专属临时根下自己的会话目录
/// （fushi_core `claimScratchSession`，D5；锁属于进程、不随 isolate 退出）+ 引擎包（[installEngineHostBindings]）+
/// ASR 包（[installAsrHostBindings]）。每个 `@pragma('vm:entry-point')` 入口与
/// `main` 在 `runApp` 之前调用：副 engine（Android `:popup` / `:second_screen` 进程、
/// 主进程里的无界面复习写入引擎、workmanager 的后台引擎）不跑 `main()`，各自调这一个
/// 函数。入口必经这里由 analyzer 规则 `fushi_process_entry_claims_scratch_session`
/// 守（BUG-4940）。
void installEntryPointHostBindings() {
  // 先于一切：之后的装配与入口代码落的在途文件都在有锁保护的会话里。
  claimScratchSession();
  installEngineHostBindings();
  installAsrHostBindings();
}

/// app 这一侧的引擎装配：每个钩子都要在这里明说（接了 / 不适用），新增钩子时这里编不过。
EngineHostBindings appEngineHostBindings() => EngineHostBindings(
  log: ErrorLogService.instance,
  paths: const AppPathsEngineBridge(),
  // 发现来源 chip 的资料源名走 i18n 出口（引擎默认是不翻译的品牌名）。
  videoMetadataProviderDisplayName:
      const HostProvided<VideoMetadataProviderDisplayName>(
        videoMetadataProviderLabel,
      ),
  evictImageCacheForFile: const HostProvided<EngineImageCacheHook>(
    _evictImageCacheForFile,
  ),
  releaseImageCacheBeforeDelete: const HostProvided<EngineImageCacheHook>(
    _releaseImageCacheBeforeDelete,
  ),
  // 词典导入/删除前释放 FFI 引擎的文件映射（BUG-1756）。
  withDictionaryMappingsReleased:
      const HostProvided<DictionaryMappingsReleasedScope>(
        FushiDicts.withMappingsReleased,
      ),
  ffmpegPlatformBackend: const HostProvided<FfmpegBackend Function()>(
    _platformFfmpegBackend,
  ),
  ffmpegPathOverride: const HostNotApplicable<String>(
    'app 没有 ffmpeg 路径配置项：按 FUSHI_FFMPEG、随包与 PATH 解析',
  ),
  ffprobePathOverride: const HostNotApplicable<String>(
    'app 没有 ffprobe 路径配置项：按 FUSHI_FFMPEG、随包与 PATH 解析',
  ),
  // 制卡 ffmpeg 的远端输入经本机中继（在线视频源伪装分片，BUG-2642 残留）：
  // 视频页登记，引擎按输入地址来查。
  ffmpegRemoteInputRoute: const HostProvided<FfmpegRemoteInputRouteResolver>(
    ffmpegRelayRouteFor,
  ),
  // 蓝光 AACS 解密的商店合规门：判据只在 StoreRestrictedCapability 写一次。
  aacsDecryptionAvailable: StoreRestrictedCapability.aacsDecryption.isAvailable,
  // PDF（栅格化 / 文本层 / 导入）都在引擎里；app 只交 PDFium 的 Flutter 初始化
  // （Windows 钉 pdfium.dll 路径并在主 isolate 试载）。
  pdfium: const HostProvided<PdfiumInitializer>(PdfEngine.ensureInitialized),
  // 漫画 OCR 整卷任务的后台 isolate：插件后端会话工厂 + MethodChannel 引导。
  ocrSessionFactory: const HostProvided<OcrSessionFactory Function()>(
    buildOrtOcrFactory,
  ),
  ocrIsolateBootstrap: HostProvided<OcrIsolateBootstrapBinding>(
    OcrIsolateBootstrapBinding(
      fushiOcrIsolateBootstrap,
      RootIsolateToken.instance,
    ),
  ),
  // Android 的 Wi-Fi 代理只有平台通道读得到。随引擎装配在每个进程 / engine 入口装上，早于
  // `primeAppProxy`，首个请求就看得见它（以前只在 `installAppNetworkBindings` 里装，没走那条路的
  // 入口整段生命周期读不到系统代理）。
  platformSystemProxyReader: Platform.isAndroid
      ? const HostProvided<PlatformSystemProxyReader>(
          readAndroidSystemProxyEnvironment,
        )
      : const HostNotApplicable<PlatformSystemProxyReader>(
          '桌面三平台引擎自己有原生读取；iOS 没有读取通道',
        ),
);

/// 装本 isolate 的引擎装配（[installEngine]，一个 isolate 只能装一次）与别的包的装配点。
void installEngineHostBindings() {
  fushiDebugPrint = debugPrint;
  installEngine(appEngineHostBindings());
  _installSiblingPackageBindings();
}

/// `fushi_engine` 以外的包的装配点（它们不在 [EngineHostBindings] 里）。
void _installSiblingPackageBindings() {
  // fushi_audio 的两个插件级装配点（charset 探测 method channel、just_audio 时长探测 +
  // path_provider 文档根）：纯 Dart 一半住 fushi_audio_core，插件实现由这里写入。
  installPlatformCharsetDetector();
  installAudiobookStoragePlatform();
  // AIFF 有声书落盘转 FLAC（Android 的 ExoPlayer 不认 AIFF）。
  installAudiobookFlacTranscoder();
  installMangaPanelDetectorFactory();
  // Calibration OCR is an offline assist.  Installing the callback does not
  // download models or create an ONNX session; both happen only when the user
  // invokes screenshot alignment and the small pack is already present.
  installGalCalibrationOcrAssist();
}
