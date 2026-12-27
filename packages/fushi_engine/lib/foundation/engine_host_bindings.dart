/// 引擎对宿主的全部装配点，一次安装（架构重构 A4，审计 engine-global-host-bindings）。
///
/// 以前这些是散在十来个库里的可写顶层变量，app（`installEngineHostBindings`）与无头服务端
/// （`installServerHostBindings`）各写一份逐行赋值清单：新增一个钩子，编译器不会提醒另一侧去装，
/// 漏装要到运行时才炸（服务端漏装有声书文档根、`:popup` 进程漏装数据根 BUG-4940）。现在：
///
/// - 钩子是 [EngineHostBindings] 的 **required** 字段；可以不给的那些是 [HostSlot]，宿主必须明说
///   「接了 / 这一侧不适用 / 还没接」。新增一个钩子，两个宿主的装配都编不过。
/// - 唯一入口 [installEngine]：一个 isolate 里只能装一次，重复安装直接抛。**每个 isolate 入口各自
///   调用**——Dart 全局按 isolate 隔离，主 isolate 装的值带不进别的 isolate（app 的各个
///   `@pragma('vm:entry-point')` 入口、服务端 CLI 入口、引擎自己起的常驻 worker isolate）。
/// - 各库原来的顶层名字（`engineLog`、`enginePaths`、`ffmpegPlatformBackendProvider` …）还在，但只是
///   读这份装配的 getter；同名 setter 标了 `@visibleForTesting`，只给测试替换单个钩子用。
///
/// 只收 `fushi_engine` 自己的钩子。`fushi_core` 的 `fushiDebugPrint`、`fushi_audio` 的
/// `AudiobookStorage.*`、ASR 包的装配点属于别的包，由宿主的入口函数与本装配一起装。
library;

import 'dart:io';

import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/host_slot.dart';
import 'package:fushi_engine/media/video/bluray/bluray_stream_decryption.dart'
    show BlurayStreamDecryptionFactory;
import 'package:fushi_engine/media/video/ffmpeg_backend.dart'
    show FfmpegBackend;
import 'package:fushi_engine/media/video/metadata/video_metadata_provider_display_name.dart'
    show
        VideoMetadataProviderDisplayName,
        defaultVideoMetadataProviderDisplayName;
import 'package:fushi_engine/ocr/ocr_host_bindings.dart'
    show OcrIsolateBootstrap;
import 'package:fushi_engine/ocr/ocr_inference.dart' show OcrSessionFactory;
import 'package:fushi_engine/pdf/pdfium_runtime.dart' show PdfiumInitializer;
import 'package:fushi_engine/tts/manga_audio/manga_audio_volume_gate.dart';
import 'package:fushi_engine/utils/misc/desktop_audio_clipper.dart'
    show FfmpegRemoteInputRoute;
import 'package:meta/meta.dart';

export 'package:fushi_engine/foundation/host_slot.dart';

/// 对一个文件做图片缓存操作的钩子。
typedef EngineImageCacheHook = Future<void> Function(File file);

/// 在词典文件映射保持释放的作用域里跑 body（见 `dictionary_engine_hooks.dart`）。
typedef DictionaryMappingsReleasedScope =
    Future<T> Function<T>(Future<T> Function() body);

/// 给定 ffmpeg 输入地址，返回该怎么连（见 `desktop_audio_clipper.dart`）。
typedef FfmpegRemoteInputRouteResolver =
    FfmpegRemoteInputRoute? Function(String inputPath);

/// OCR 后台 isolate 的引导：顶层函数 + 可跨 isolate 发送的参数。
/// 读平台的系统代理，回 environment 片段（`https_proxy` / `http_proxy` / `no_proxy`）。
typedef PlatformSystemProxyReader = Future<Map<String, String>> Function();

final class OcrIsolateBootstrapBinding {
  const OcrIsolateBootstrapBinding(this.bootstrap, this.argument);

  final OcrIsolateBootstrap bootstrap;

  /// 传给 [bootstrap] 的参数（必须可跨 isolate 发送，如 `RootIsolateToken`）。
  final Object? argument;
}

/// 引擎对宿主的全部装配点。字段说明见各库里同名的 getter。
///
/// 不在这里的顶层写口由 `engine_host_bindings_test.dart` 的清单守着（多一个即红），只有三类：
/// **偏好**读取器（出站代理的四个 `appUserProxy*Reader` 与 `miningAnimatedPlayOnceReader`，偏好
/// 一读出来就由 `PreferencesRepository` 接上，不是进程入口的事）；`installAudiobookFlacTranscoder`（不收宿主的任何东西，只是把引擎自己的
/// 编码器接到下层包 `fushi_audio` 的静态口上）；以及只给测试换实现用的测试缝。
@hostAssembly
final class EngineHostBindings {
  const EngineHostBindings({
    required this.log,
    required this.paths,
    required this.videoMetadataProviderDisplayName,
    required this.evictImageCacheForFile,
    required this.releaseImageCacheBeforeDelete,
    required this.withDictionaryMappingsReleased,
    required this.ffmpegPlatformBackend,
    required this.ffmpegPathOverride,
    required this.ffprobePathOverride,
    required this.ffmpegRemoteInputRoute,
    required this.blurayStreamDecryption,
    required this.pdfium,
    required this.ocrSessionFactory,
    required this.ocrIsolateBootstrap,
    required this.platformSystemProxyReader,
    required this.mangaAudioVolumeGate,
  });

  /// 引擎自己起的常驻 worker isolate（内置 BT 引擎）：只把日志转回主 isolate，别的钩子它用不到，
  /// 逐个写明不适用——worker 里读到数据根 / ffmpeg 就是编程错误，如实抛。
  const EngineHostBindings.forwardingWorker({required this.log})
    : paths = const UninstalledEnginePaths(),
      videoMetadataProviderDisplayName = const HostNotApplicable(
        'worker isolate 不渲染来源名',
      ),
      evictImageCacheForFile = const HostNotApplicable('worker isolate 没有图片缓存'),
      releaseImageCacheBeforeDelete = const HostNotApplicable(
        'worker isolate 没有图片缓存',
      ),
      withDictionaryMappingsReleased = const HostNotApplicable(
        'worker isolate 不碰词典文件',
      ),
      ffmpegPlatformBackend = const HostNotApplicable(
        'worker isolate 不跑 ffmpeg',
      ),
      ffmpegPathOverride = const HostNotApplicable('worker isolate 不跑 ffmpeg'),
      ffprobePathOverride = const HostNotApplicable('worker isolate 不跑 ffmpeg'),
      ffmpegRemoteInputRoute = const HostNotApplicable(
        'worker isolate 不跑 ffmpeg',
      ),
      blurayStreamDecryption = const HostNotApplicable('worker isolate 不放蓝光'),
      pdfium = const HostNotApplicable('worker isolate 不读 PDF'),
      ocrSessionFactory = const HostNotApplicable('worker isolate 不跑 OCR'),
      ocrIsolateBootstrap = const HostNotApplicable('worker isolate 不跑 OCR'),
      platformSystemProxyReader = const HostNotApplicable(
        'worker isolate 不发要解析系统代理的出站请求',
      ),
      mangaAudioVolumeGate = const HostNotApplicable('worker isolate 不扫书库');

  /// 结构化日志（`engineLog`）。
  final EngineLogSink log;

  /// 数据根（`enginePaths`）。
  final EnginePaths paths;

  /// 资料源的用户可见名（`videoMetadataProviderDisplayName`）；不适用 = 不翻译的品牌名。
  final HostSlot<VideoMetadataProviderDisplayName>
  videoMetadataProviderDisplayName;

  /// 写后驱逐图片缓存（`evictImageCacheForFile`）；不适用 = 宿主没有图片缓存。
  final HostSlot<EngineImageCacheHook> evictImageCacheForFile;

  /// 删前释放图片缓存对文件的引用（`releaseImageCacheBeforeDelete`）。
  final HostSlot<EngineImageCacheHook> releaseImageCacheBeforeDelete;

  /// 删 / 覆盖词典文件前释放 FFI 引擎的映射（`withDictionaryMappingsReleased`）；不适用 = 宿主没装
  /// 词典引擎，直接跑 body。
  final HostSlot<DictionaryMappingsReleasedScope>
  withDictionaryMappingsReleased;

  /// 平台专属 ffmpeg 后端（`ffmpegPlatformBackendProvider`）；不适用 = 走系统 CLI。
  final HostSlot<FfmpegBackend Function()> ffmpegPlatformBackend;

  /// 宿主配置的 ffmpeg / ffprobe 路径（`ffmpegPathOverride` / `ffprobePathOverride`）；不适用 = 没有
  /// 这项配置，按 `FUSHI_FFMPEG` 与 PATH 走。
  final HostSlot<String> ffmpegPathOverride;
  final HostSlot<String> ffprobePathOverride;

  /// ffmpeg 远端输入的连法（`ffmpegRemoteInputRouteResolver`）；不适用 = 直连。
  final HostSlot<FfmpegRemoteInputRouteResolver> ffmpegRemoteInputRoute;

  /// 加密蓝光码流的解密实现（`blurayStreamDecryptionFactory`）；不适用 = 密文如实报加密。
  final HostSlot<BlurayStreamDecryptionFactory> blurayStreamDecryption;

  /// PDFium 的初始化（`ensurePdfium`）：PDF 的打开 / 栅格化 / 文本层都在引擎里，宿主只交「怎么把
  /// PDFium 动态库加载起来」；不适用 = 宿主没有 PDFium，碰 PDF 的引擎入口如实抛。
  final HostSlot<PdfiumInitializer> pdfium;

  /// 在后台 isolate 里构造 OCR 会话工厂的顶层函数（`ocrSessionFactoryBuilder`）。
  final HostSlot<OcrSessionFactory Function()> ocrSessionFactory;

  /// OCR 后台 isolate 的引导（`ocrIsolateBootstrap` / `ocrIsolateBootstrapArg`）；不适用 = 不需要引导。
  final HostSlot<OcrIsolateBootstrapBinding> ocrIsolateBootstrap;

  /// 移动端的系统代理读取（`resolveSystemProxyEnvironment`）：返回 `findProxyFromEnvironment` 用的
  /// environment 片段。纯 Dart 读不到 Android 的 Wi-Fi 代理（只进 `ConnectivityManager`），要宿主经
  /// 平台通道读；桌面三平台引擎自己有原生读取，不用它。
  final HostSlot<PlatformSystemProxyReader> platformSystemProxyReader;

  /// 一卷漫画的有声产物现在谁在用（`mangaAudioVolumeGate`）：来源扫描就地换页表时与标注 / 生成 /
  /// 导入导出互斥；不适用 = 宿主没有这些任务，没有人会忙。
  final HostSlot<MangaAudioVolumeGate> mangaAudioVolumeGate;

  /// 钩子表（`docs/agent/server-parity-gaps.md` 的生成段读它）。
  List<HostSlotEntry> get slots => <HostSlotEntry>[
    HostSlotEntry(
      'videoMetadataProviderDisplayName',
      videoMetadataProviderDisplayName,
    ),
    HostSlotEntry('evictImageCacheForFile', evictImageCacheForFile),
    HostSlotEntry(
      'releaseImageCacheBeforeDelete',
      releaseImageCacheBeforeDelete,
    ),
    HostSlotEntry(
      'withDictionaryMappingsReleased',
      withDictionaryMappingsReleased,
    ),
    HostSlotEntry('ffmpegPlatformBackend', ffmpegPlatformBackend),
    HostSlotEntry('ffmpegPathOverride', ffmpegPathOverride),
    HostSlotEntry('ffprobePathOverride', ffprobePathOverride),
    HostSlotEntry('ffmpegRemoteInputRoute', ffmpegRemoteInputRoute),
    HostSlotEntry('blurayStreamDecryption', blurayStreamDecryption),
    HostSlotEntry('pdfium', pdfium),
    HostSlotEntry('ocrSessionFactory', ocrSessionFactory),
    HostSlotEntry('ocrIsolateBootstrap', ocrIsolateBootstrap),
    HostSlotEntry('platformSystemProxyReader', platformSystemProxyReader),
    HostSlotEntry('mangaAudioVolumeGate', mangaAudioVolumeGate),
  ];
}

const String _kUninstalled = '这个 isolate 还没调 installEngine';

/// 还没安装时的读数：与安装机制出现之前各顶层变量的默认值逐项相同（纯 Dart 单测不装也能跑；
/// 数据根没装就读是编程错误，[UninstalledEnginePaths] 如实抛）。蓝光解密也不例外：
/// 没人装的后台 isolate 不解密、不读取也不下载播放配置。
final EngineHostBindings _uninstalled = EngineHostBindings(
  log: const StderrEngineLogSink(),
  paths: const UninstalledEnginePaths(),
  videoMetadataProviderDisplayName: const HostNotApplicable(_kUninstalled),
  evictImageCacheForFile: const HostNotApplicable(_kUninstalled),
  releaseImageCacheBeforeDelete: const HostNotApplicable(_kUninstalled),
  withDictionaryMappingsReleased: const HostNotApplicable(_kUninstalled),
  ffmpegPlatformBackend: const HostNotApplicable(_kUninstalled),
  ffmpegPathOverride: const HostNotApplicable(_kUninstalled),
  ffprobePathOverride: const HostNotApplicable(_kUninstalled),
  ffmpegRemoteInputRoute: const HostNotApplicable(_kUninstalled),
  blurayStreamDecryption: const HostNotApplicable(_kUninstalled),
  pdfium: const HostNotApplicable(_kUninstalled),
  ocrSessionFactory: const HostNotApplicable(_kUninstalled),
  ocrIsolateBootstrap: const HostNotApplicable(_kUninstalled),
  platformSystemProxyReader: const HostNotApplicable(_kUninstalled),
  mangaAudioVolumeGate: const HostNotApplicable(_kUninstalled),
);

EngineHostBindings _current = _uninstalled;

/// [installEngine] 装进来的那一份（[_current] 可能已被测试 setter 换掉个别项）。
EngineHostBindings? _installedBindings;
bool _installed = false;

/// 本 isolate 当前的装配（没装过 = 默认读数）。
EngineHostBindings get engineHostBindings => _current;

/// 本 isolate 装过没有。
bool get isEngineInstalled => _installed;

/// 安装本 isolate 的引擎装配。一个 isolate 只能装一次：重复安装是编程错误（两处入口各装各的，
/// 后装的悄悄顶掉先装的），直接抛。测试要重装先 [resetEngineBindings]。
void installEngine(EngineHostBindings bindings) {
  if (_installed) {
    throw StateError(
      'installEngine 已经在这个 isolate 里调用过：引擎装配只能装一次。'
      '测试里要换装配先调 resetEngineBindings()。',
    );
  }
  _current = bindings;
  _installedBindings = bindings;
  _installed = true;
}

/// 卸下 [bindings]——必须就是本 isolate 当前装着的那一份。给「一次运行一份装配」的宿主用：服务端
/// CLI 的一次运行装自己的数据根与日志，运行收尾（日志关闭之前）卸下，同一进程里下一次运行再装自己的。
/// 卸的不是当前那份即抛：两次运行的装配交错了。
void uninstallEngine(EngineHostBindings bindings) {
  if (!_installed || !identical(_installedBindings, bindings)) {
    throw StateError('uninstallEngine：要卸的不是本 isolate 当前装着的那份引擎装配');
  }
  _current = _uninstalled;
  _installedBindings = null;
  _installed = false;
}

/// 回到没装过的状态（测试用）。
@visibleForTesting
void resetEngineBindings() {
  _current = _uninstalled;
  _installedBindings = null;
  _installed = false;
}

/// 测试 setter 的落点：就地换掉当前装配里的几项（不改变「装过没有」）。
void _patch({
  EngineLogSink? log,
  EnginePaths? paths,
  HostSlot<VideoMetadataProviderDisplayName>? videoMetadataProviderDisplayName,
  HostSlot<EngineImageCacheHook>? evictImageCacheForFile,
  HostSlot<EngineImageCacheHook>? releaseImageCacheBeforeDelete,
  HostSlot<DictionaryMappingsReleasedScope>? withDictionaryMappingsReleased,
  HostSlot<FfmpegBackend Function()>? ffmpegPlatformBackend,
  HostSlot<String>? ffmpegPathOverride,
  HostSlot<String>? ffprobePathOverride,
  HostSlot<FfmpegRemoteInputRouteResolver>? ffmpegRemoteInputRoute,
  HostSlot<BlurayStreamDecryptionFactory>? blurayStreamDecryption,
  HostSlot<PdfiumInitializer>? pdfium,
  HostSlot<OcrSessionFactory Function()>? ocrSessionFactory,
  HostSlot<OcrIsolateBootstrapBinding>? ocrIsolateBootstrap,
  HostSlot<PlatformSystemProxyReader>? platformSystemProxyReader,
  HostSlot<MangaAudioVolumeGate>? mangaAudioVolumeGate,
}) {
  final EngineHostBindings b = _current;
  _current = EngineHostBindings(
    log: log ?? b.log,
    paths: paths ?? b.paths,
    videoMetadataProviderDisplayName:
        videoMetadataProviderDisplayName ?? b.videoMetadataProviderDisplayName,
    evictImageCacheForFile: evictImageCacheForFile ?? b.evictImageCacheForFile,
    releaseImageCacheBeforeDelete:
        releaseImageCacheBeforeDelete ?? b.releaseImageCacheBeforeDelete,
    withDictionaryMappingsReleased:
        withDictionaryMappingsReleased ?? b.withDictionaryMappingsReleased,
    ffmpegPlatformBackend: ffmpegPlatformBackend ?? b.ffmpegPlatformBackend,
    ffmpegPathOverride: ffmpegPathOverride ?? b.ffmpegPathOverride,
    ffprobePathOverride: ffprobePathOverride ?? b.ffprobePathOverride,
    ffmpegRemoteInputRoute: ffmpegRemoteInputRoute ?? b.ffmpegRemoteInputRoute,
    blurayStreamDecryption: blurayStreamDecryption ?? b.blurayStreamDecryption,
    pdfium: pdfium ?? b.pdfium,
    ocrSessionFactory: ocrSessionFactory ?? b.ocrSessionFactory,
    ocrIsolateBootstrap: ocrIsolateBootstrap ?? b.ocrIsolateBootstrap,
    platformSystemProxyReader:
        platformSystemProxyReader ?? b.platformSystemProxyReader,
    mangaAudioVolumeGate: mangaAudioVolumeGate ?? b.mangaAudioVolumeGate,
  );
}

/// 把测试写进 setter 的可空值换成槽位（null = 不适用）。
HostSlot<T> _slotOf<T extends Object>(T? value) =>
    value == null ? HostNotApplicable<T>('测试里置空') : HostProvided<T>(value);

// ── 各钩子的读口（原来各库里的可写顶层变量；各库 `export … show` 这里的同名成员）。同名 setter 只给
//    测试替换单个钩子用：生产代码改装配只有 [installEngine] 一条路。

/// 本 isolate 的日志出口（没装 = stderr）。
EngineLogSink get engineLog => _current.log;

@visibleForTesting
set engineLog(EngineLogSink sink) => _patch(log: sink);

/// 本 isolate 的数据根（没装就读即抛）。
EnginePaths get enginePaths => _current.paths;

@visibleForTesting
set enginePaths(EnginePaths paths) => _patch(paths: paths);

/// 资料源的用户可见名（宿主不适用时是不翻译的品牌名）。
VideoMetadataProviderDisplayName get videoMetadataProviderDisplayName =>
    _current.videoMetadataProviderDisplayName.valueOrNull ??
    defaultVideoMetadataProviderDisplayName;

@visibleForTesting
set videoMetadataProviderDisplayName(VideoMetadataProviderDisplayName name) =>
    _patch(
      videoMetadataProviderDisplayName:
          HostProvided<VideoMetadataProviderDisplayName>(name),
    );

Future<void> _noImageCache(File _) async {}

/// 写后驱逐图片缓存（宿主没有图片缓存时什么也不做）。
EngineImageCacheHook get evictImageCacheForFile =>
    _current.evictImageCacheForFile.valueOrNull ?? _noImageCache;

@visibleForTesting
set evictImageCacheForFile(EngineImageCacheHook hook) =>
    _patch(evictImageCacheForFile: HostProvided<EngineImageCacheHook>(hook));

/// 删前释放图片缓存对文件的引用（宿主没有图片缓存时什么也不做）。
EngineImageCacheHook get releaseImageCacheBeforeDelete =>
    _current.releaseImageCacheBeforeDelete.valueOrNull ?? _noImageCache;

@visibleForTesting
set releaseImageCacheBeforeDelete(EngineImageCacheHook hook) => _patch(
  releaseImageCacheBeforeDelete: HostProvided<EngineImageCacheHook>(hook),
);

Future<T> _runWithoutDictionaryEngine<T>(Future<T> Function() body) => body();

/// 在词典文件映射保持释放的作用域里跑 body（宿主没装词典引擎时直接跑）。
DictionaryMappingsReleasedScope get withDictionaryMappingsReleased =>
    _current.withDictionaryMappingsReleased.valueOrNull ??
    _runWithoutDictionaryEngine;

@visibleForTesting
set withDictionaryMappingsReleased(DictionaryMappingsReleasedScope scope) =>
    _patch(
      withDictionaryMappingsReleased:
          HostProvided<DictionaryMappingsReleasedScope>(scope),
    );

/// 平台专属 ffmpeg 后端；null = 走系统 CLI。
FfmpegBackend Function()? get ffmpegPlatformBackendProvider =>
    _current.ffmpegPlatformBackend.valueOrNull;

@visibleForTesting
set ffmpegPlatformBackendProvider(FfmpegBackend Function()? provider) =>
    _patch(ffmpegPlatformBackend: _slotOf<FfmpegBackend Function()>(provider));

/// 宿主配置的 ffmpeg 路径；null = 没有这项配置。
String? get ffmpegPathOverride => _current.ffmpegPathOverride.valueOrNull;

@visibleForTesting
set ffmpegPathOverride(String? path) =>
    _patch(ffmpegPathOverride: _slotOf<String>(path));

/// 宿主配置的 ffprobe 路径；null = 没有这项配置。
String? get ffprobePathOverride => _current.ffprobePathOverride.valueOrNull;

@visibleForTesting
set ffprobePathOverride(String? path) =>
    _patch(ffprobePathOverride: _slotOf<String>(path));

/// ffmpeg 远端输入的连法；null = 直连。
FfmpegRemoteInputRouteResolver? get ffmpegRemoteInputRouteResolver =>
    _current.ffmpegRemoteInputRoute.valueOrNull;

@visibleForTesting
set ffmpegRemoteInputRouteResolver(FfmpegRemoteInputRouteResolver? resolver) =>
    _patch(
      ffmpegRemoteInputRoute: _slotOf<FfmpegRemoteInputRouteResolver>(resolver),
    );

/// 加密蓝光码流的解密实现；null = 本构建 / 本平台不带，密文报 `BlurayEncryptedStreamException`。app 按
/// `StoreRestrictedCapability.aacsDecryption` 决定装不装，实现也不进 iOS 二进制。
BlurayStreamDecryptionFactory? get blurayStreamDecryptionFactory =>
    _current.blurayStreamDecryption.valueOrNull;

@visibleForTesting
set blurayStreamDecryptionFactory(BlurayStreamDecryptionFactory? factory) =>
    _patch(
      blurayStreamDecryption: _slotOf<BlurayStreamDecryptionFactory>(factory),
    );

final MangaAudioVolumeGate _soleMangaAudioVolumeGate =
    SoleMangaAudioVolumeGate();

/// 一卷漫画有声产物的占用口（宿主没有制作任务时只排队，不会忙）。
MangaAudioVolumeGate get mangaAudioVolumeGate =>
    _current.mangaAudioVolumeGate.valueOrNull ?? _soleMangaAudioVolumeGate;

@visibleForTesting
set mangaAudioVolumeGate(MangaAudioVolumeGate gate) =>
    _patch(mangaAudioVolumeGate: HostProvided<MangaAudioVolumeGate>(gate));

/// 宿主的 PDFium 初始化；null = 宿主没有 PDFium。读它的是 `ensurePdfium`。
PdfiumInitializer? get pdfiumInitializer => _current.pdfium.valueOrNull;

@visibleForTesting
set pdfiumInitializer(PdfiumInitializer? initializer) =>
    _patch(pdfium: _slotOf<PdfiumInitializer>(initializer));

/// 在后台 isolate 里构造 OCR 会话工厂（顶层函数）；null = 没装。
OcrSessionFactory Function()? get ocrSessionFactoryBuilder =>
    _current.ocrSessionFactory.valueOrNull;

@visibleForTesting
set ocrSessionFactoryBuilder(OcrSessionFactory Function()? builder) =>
    _patch(ocrSessionFactory: _slotOf<OcrSessionFactory Function()>(builder));

/// OCR 后台 isolate 启动后第一件事（顶层函数；null = 不需要引导）。
OcrIsolateBootstrap? get ocrIsolateBootstrap =>
    _current.ocrIsolateBootstrap.valueOrNull?.bootstrap;

/// 测试替换引导回调（参数保留当前值）。
@visibleForTesting
set ocrIsolateBootstrap(OcrIsolateBootstrap? bootstrap) => _patch(
  ocrIsolateBootstrap: _slotOf<OcrIsolateBootstrapBinding>(
    bootstrap == null
        ? null
        : OcrIsolateBootstrapBinding(bootstrap, ocrIsolateBootstrapArg),
  ),
);

/// 传给 [ocrIsolateBootstrap] 的参数（必须可跨 isolate 发送，如 `RootIsolateToken`）。
Object? get ocrIsolateBootstrapArg =>
    _current.ocrIsolateBootstrap.valueOrNull?.argument;

/// 测试替换引导参数（回调保留当前值；没有回调时不生效——参数只随回调存在）。
@visibleForTesting
set ocrIsolateBootstrapArg(Object? argument) {
  final OcrIsolateBootstrap? bootstrap = ocrIsolateBootstrap;
  if (bootstrap == null) return;
  _patch(
    ocrIsolateBootstrap: HostProvided<OcrIsolateBootstrapBinding>(
      OcrIsolateBootstrapBinding(bootstrap, argument),
    ),
  );
}
