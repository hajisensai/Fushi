/// 把 `fushi_asr_core` 装配到 Fushi 上的**唯一入口**。
///
/// ASR 的算法层抽成了独立仓库（`fushi_asr_core`，纯 Dart、零 Flutter），它不自带 ONNX
/// 后端、不知道数据根在哪、不知道出站要不要走代理。这些都做成了可替换的装配点，
/// 由宿主装上——本文件就是本仓的那份装配。
///
/// **为什么收在一个文件里**：转录服务有两个生产实例化点（转录弹层与设置页模型区）。
/// 两处各写一遍装配参数，迟早会漏掉一处，表现是「设置页能用、导入弹层不能用」这种
/// 非对称 bug。所以两处都调 [createAsrTranscriptionService]，装配参数只有这一份。
library;

import 'dart:io';

import 'package:fushi_asr_core/asr_core.dart' as asr;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show BackgroundIsolateBinaryMessenger, RootIsolateToken;

import 'package:fushi/src/asr_host/asr_memory_gate.dart';
import 'package:fushi/src/asr_host/asr_model_catalog.dart';
import 'package:fushi/src/asr_host/gpu_acceleration.dart';
import 'package:fushi/src/onnx/onnx_backend.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/moss_provisioning.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart';
import 'package:fushi_engine/utils/misc/helper_process_registry.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi_engine/asr/fushi_asr_ffmpeg_backend.dart';
export 'package:fushi/src/asr_host/asr_memory_gate.dart'
    show AsrInsufficientMemoryException, MemoryGatedAsrTranscriptionService;
export 'package:fushi_engine/asr/fushi_asr_ffmpeg_backend.dart'
    show FushiAsrFfmpegBackend;
export 'package:fushi_engine/media/video/subtitle/asr_proofread/moss_provisioning.dart'
    show MossBackendDecision, MossProvisionStatus, MossUnavailableCode;
export 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart'
    show VideoSubtitleLanguage;
export 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_recognizer_factory.dart'
    show
        MossBackendPreference,
        VideoSubtitleRecognizerChoice,
        VideoSubtitleSegmenterMode;

/// 在后台转录 isolate 里建 ONNX 会话工厂。
///
/// **必须是顶层函数**：它要跨 isolate 边界发送，闭包过不去。
///
/// 后端按平台挑（桌面 dart:ffi、移动端插件），见 [buildAppOnnxSessionFactory]。
asr.OnnxSessionFactory buildFushiOnnxFactory() =>
    buildAppOnnxSessionFactory(logName: asr.kAsrLogName);

/// 后台转录 isolate 的宿主前置初始化。
///
/// 做两件事，都**必须**在后台 isolate 里重做一遍（Dart 全局按 isolate 隔离）：
///
/// 1. 挂上 binary messenger：本仓的 ONNX 后端是 method channel 插件，后台 isolate
///    不挂就发不出方法调用——这是整条 ASR 链路上唯一的结构性 Flutter 依赖。
/// 2. 装模型注册表：后台那侧 `asrModelPackFor(spec.language)`
///    （`asr_transcribe_isolate.dart`）读的是**它自己**的全局注册表。不装就是内置
///    表，用户选了别的模型 / 接了自带模型时，这边会按**另一个包**的文件名、架构、
///    blank 记号去装载——而 spec 里的模型目录又是主 isolate 按正确的包算好的，
///    于是变成「目录对、元数据错」的静默错解码，不会报错只会出乱码。
///
/// 同样**必须是顶层函数**（要跨 isolate 边界发送，闭包过不去）。参数是
/// [fushiAsrBackend] 拼的 `[RootIsolateToken?, 模型目录文件路径]`——两样都是可发送值。
void fushiAsrIsolateBootstrap(Object arg) {
  final List<Object?> payload = arg as List<Object?>;
  final Object? token = payload.isEmpty ? null : payload.first;
  // 纯后台 isolate 起的转录拿不到 token（见 [fushiAsrBackend]）：不挂 messenger，
  // 让后端自己炸出可读的错，但注册表照装——它与 method channel 无关。
  if (token is RootIsolateToken) {
    BackgroundIsolateBinaryMessenger.ensureInitialized(token);
  }
  final Object? catalogPath = payload.length > 1 ? payload[1] : null;
  if (catalogPath is String && catalogPath.isNotEmpty) {
    asr.asrModelRegistry = buildAsrModelRegistry(
      readAsrModelCatalogSync(File(catalogPath)),
    );
  }
}

/// 本仓的后台 isolate 装配。
///
/// `RootIsolateToken.instance` 在纯后台 isolate 里可能为 null（例如从别的 isolate
/// 起转录）；bootstrap 会跳过挂 messenger 那一步，让后端自己去炸出可读的错，而不是
/// 在这里静默继续。
///
/// 传过去的是目录**文件路径**而不是注册表快照：`AsrIsolateBackend` 在
/// [createAsrTranscriptionService] 时构造一次，而服务的生命周期是「弹层打开到关闭」
/// ——用户正是在这中间换模型的。快照会停在打开弹层那一刻，于是后台按**旧包**的
/// 架构 / blankToken / indexType 去装载主 isolate 按**新包**算好的目录，不报错，
/// 只出乱码。路径是常量，内容每次起 isolate 时现读，而 [saveAsrModelCatalog] 是
/// 先落盘再改本进程状态，所以盘上永远不落后于内存。
asr.AsrIsolateBackend fushiAsrBackend() => asr.AsrIsolateBackend(
  buildFactory: buildFushiOnnxFactory,
  bootstrap: fushiAsrIsolateBootstrap,
  bootstrapArg: <Object?>[RootIsolateToken.instance, _asrModelCatalogPath],
);

/// 把 `fushi_asr_core` 的三个装配点接到本仓的实现上。
///
/// 经 `installEntryPointHostBindings()` 在每个 Dart entry point 的 `runApp` 之前
/// 调用。**不要**放进 `AppModel.initialise()`：弹窗词典等 entry point 走的是
/// `initialiseForDictionaryPopup()`，不经 `initialise()`；副 engine 也不跑
/// `main()`，所以各入口自己调（BUG-4940）。
///
/// 注意这三个装配点都是**根 isolate 的全局变量**，`Isolate.spawn` 出去的后台
/// 转录 isolate 一个都带不过去（Dart 全局按 isolate 隔离）。后台那边的装配走
/// [fushiAsrBackend] 经 `AsrIsolateBackend` 送过去，不是靠这里。
void installAsrHostBindings() {
  // 模型缓存与转录任务目录仍落在本应用的数据根下，与抽包前逐字一致。
  asr.asrSupportRootResolver = AppPaths.supportRootDirectory;

  // 模型下载必须经全应用统一的出站装配点（代理策略 + 局域网直连闸门 +
  // 连接超时）。装的是**工厂**不是已建好的 client：代理表要等
  // `primeAppProxy()` 跑完才准，惰性调用才拿得到 prime 之后的结果。
  asr.asrHttpClientFactory = ({Duration? connectionTimeout}) =>
      createAppHttpClient(connectionTimeout: connectionTimeout);

  // 包里默认写 stderr（CLI 场景要把字幕留给 stdout）；app 里走 debugPrint。
  asr.asrLogSink = (String message) => debugPrint(message);
}

/// 本进程当前的模型目录（用户选择 + 自带包）。
///
/// 与 `asr.asrModelRegistry` 一起是同一件事的两面：目录是可编辑的**源**，注册表是
/// 按它组装出来的**结果**，包里所有 `asrModelPackFor()` 读的是后者。两者只在
/// [applyAsrModelCatalog] 里一起换，不允许分别赋值。
AsrModelCatalog _asrModelCatalog = AsrModelCatalog.empty;

/// 目录文件的绝对路径，解析一次记下来。
///
/// 后台 isolate 的引导要用它（同步读），而数据根解析是异步的、那侧也没装解析器
/// ——所以在主 isolate 这边解析好，路径本身当可发送值带过去。空串 = 还没
/// [loadAsrModelCatalog] 过（弹窗词典等不经 `main()` 的 entry point），此时两侧
/// 都用内置表，仍然一致。
String _asrModelCatalogPath = '';

AsrModelCatalog get asrModelCatalog => _asrModelCatalog;

/// 把一份目录装进本进程：组装注册表 + 记住目录。不落盘（落盘见
/// [saveAsrModelCatalog]），因为启动时读回来的那次不需要再写一遍。
void applyAsrModelCatalog(AsrModelCatalog catalog) {
  _asrModelCatalog = catalog;
  asr.asrModelRegistry = buildAsrModelRegistry(catalog);
}

/// 启动时读回用户的模型目录并装上。
///
/// 在 [installAsrHostBindings] **之后**调用：它要读数据根，而数据根的解析器正是
/// 前者装的。读不出来（文件损坏 / 配错）不能拦住启动——ASR 只是一个功能，整个 app
/// 不该为它起不来；退回内置表并把原因打进日志。
Future<void> loadAsrModelCatalog() async {
  try {
    _asrModelCatalogPath = (await asrModelCatalogFile()).path;
    applyAsrModelCatalog(await readAsrModelCatalog());
  } catch (error) {
    applyAsrModelCatalog(AsrModelCatalog.empty);
    debugPrint('[Fushi] ASR model catalog load failed: $error');
  }
}

/// 改动目录：先落盘再装进本进程。
///
/// 顺序是刻意的——写盘失败时本进程状态保持不变，用户看到的仍是上一份选择，而不是
/// 「界面上换了、下次启动又变回去」这种只有重启才发现的假成功。
Future<void> saveAsrModelCatalog(AsrModelCatalog catalog) async {
  await writeAsrModelCatalog(catalog);
  applyAsrModelCatalog(catalog);
}

/// 建一个装配好的转录服务。生产实例化点都调这里。
///
/// [audioProfile] 是调用方对素材的断言（见 [asr.AsrAudioProfile]）：
/// - 有声书（默认）是干净朗读：语音与静默能量差 30 dB 以上、双模态可分，能量
///   门限够用且免掉每 32 ms 一次 ONNX 前向；
/// - 视频（动画 / 影视 / 带 BGM 的音源）必须传 mixedAudio：日语会换成 Parakeet
///   并走无 VAD 滑窗——2026-10-15 在 8 集动画上读音 CER 20.7% → 13.9%。
///
/// 返回的是 [MemoryGatedAsrTranscriptionService]：Android / iOS 上 `start` 前先按
/// 设备可用内存（Android `/proc`、iOS jetsam 额度）判模型跑不跑得动，跑不动抛
/// [AsrInsufficientMemoryException]（反馈 jbTZ4GIEyU / EnDAyv9ouF：手机转录被系统
/// 杀）。所有生产入口都经这里，门槛只此一处。
asr.AsrTranscriptionService createAsrTranscriptionService({
  asr.AsrAudioProfile audioProfile = asr.AsrAudioProfile.cleanSpeech,
}) => MemoryGatedAsrTranscriptionService(
  audioProfile: audioProfile,
  backend: fushiAsrBackend(),
  // 根 isolate 的装载器（plan 探测 EP、进程内路径装载）先确保 GPU 环境已
  // 激活（CUDA 注册）；后台 isolate 共享同一个插件实例，注册是进程级的，不必
  // 再来一遍。
  loader: asr.AsrEngineLoader(
    factory: GpuAwareOnnxSessionFactory(buildFushiOnnxFactory()),
  ),
  pcm: asr.FfmpegAsrPcmSource(backend: const FushiAsrFfmpegBackend()),
  openStore: openAsrModelStore,
);

/// MOSS / `nvidia-smi` 等外部子进程的启动器：一律经 [HelperProcessRegistry]
/// 登记（app 退出 / 应用内更新前统一终止，与 ffmpeg 同一套）。
Future<Process> appAsrProcessStarter(
  String executable,
  List<String> arguments,
) => HelperProcessRegistry.instance.start(executable, arguments);

/// 视频字幕管线挑识别器的 app 装配：ASR 服务工厂与 [createAsrTranscriptionService]
/// 同一份，子进程走 [appAsrProcessStarter]。判定规则见
/// [resolveVideoSubtitleRecognizer]（不在这里下载；[VideoSubtitleSegmenterMode.moss]
/// 而 MOSS 不可用时抛 `VideoSubtitleRecognizeFailure`）。
Future<VideoSubtitleRecognizerChoice> resolveAppVideoSubtitleRecognizer({
  required VideoSubtitleSegmenterMode mode,
  MossBackendPreference mossBackend = MossBackendPreference.auto,
  VideoSubtitleLanguage language = VideoSubtitleLanguage.japanese,
  asr.AsrAudioProfile audioProfile = asr.AsrAudioProfile.mixedAudio,
}) => resolveVideoSubtitleRecognizer(
  mode: mode,
  mossBackend: mossBackend,
  language: language,
  audioProfile: audioProfile,
  serviceFactory: (asr.AsrAudioProfile profile) =>
      createAsrTranscriptionService(audioProfile: profile),
  startProcess: appAsrProcessStarter,
);

/// 音乐库歌词转录用哪种素材：默认 `song`（识别前先做人声分离，上游
/// `asr_vocal_separation.dart`）；手机上按内存门槛估算放不下分离那一截时退回
/// `mixedAudio`（判据 [songAsrAudioProfileFor]）。桌面端不探测、不建服务。
Future<asr.AsrAudioProfile> appMusicAsrAudioProfile(
  asr.AsrLanguage language, {
  DeviceMemorySnapshot? Function() memoryProbe = readDeviceMemorySnapshot,
}) async {
  final DeviceMemorySnapshot? memory = memoryProbe();
  if (memory == null) return asr.AsrAudioProfile.song;
  // 估算要按真正会跑的变体（已在盘的优先），与开跑时内存门槛同一个口径。
  final asr.AsrTranscribePlan plan = await createAsrTranscriptionService(
    audioProfile: asr.AsrAudioProfile.song,
  ).plan(language: language, preference: asr.AsrAccelerationPreference.auto);
  return songAsrAudioProfileFor(
    songPack: asr.asrModelPackFor(language, profile: asr.AsrAudioProfile.song),
    variant: plan.variant,
    memory: memory,
  );
}

/// 本机 MOSS（audio.cpp 运行库 + 权重）在 [backend] 偏好下的就绪状态。
Future<MossProvisionStatus> appMossProvisionStatus(
  MossBackendPreference backend,
) => mossProvisionStatus(backend: backend, startProcess: appAsrProcessStarter);

/// 下载并装好 MOSS。**以 Stream 正常结束为「可用」**：下载器的 `done` 事件早于
/// sha256 校验与解压。
///
/// 出站走 [installAsrHostBindings] 装进 `asr.asrHttpClientFactory` 的
/// `createAppHttpClient`（代理策略 + 局域网直连闸门）：上游 `ModelFileDownloader`
/// 不传 client 时用的就是 `createAsrHttpClient()`，即这个装配点，所以这里不另传。
Stream<asr.ModelDownloadEvent> appEnsureMossProvisioned(
  MossBackendPreference backend, {
  asr.AsrCancellationToken? cancellation,
}) => ensureMossProvisioned(
  backend: backend,
  startProcess: appAsrProcessStarter,
  cancellation: cancellation,
);

/// 本机全部 MOSS 文件（所有后端的运行库 + 权重）占的字节：删除确认框写清会释放
/// 多少。数据根由 [installAsrHostBindings] 装的 `asrSupportRootResolver` 决定。
Future<int> appMossProvisionedDiskBytes() => mossProvisionedDiskBytes();

/// 删除本机全部 MOSS 运行库与权重，返回释放的字节数（之后下载会整套重下）。
Future<int> appDeleteMossProvisioned() => deleteMossProvisioned();

/// 打开某语言当前模型包的磁盘目录。
///
/// 内置包走包里的默认（`<数据根>/asr_models/<id>`）；**手动接入的本地包用用户
/// 自己那个文件夹**。这一处注入同时决定了四条路径看的是哪个目录：就绪判定
/// （`plan`）、下载（`downloadModel`）、进程内装载，以及后台 isolate 的
/// `spec.storeDirPath`——包里这四处都从 `openStore` 取 store。
///
/// 不注入的话本地模型恒判未就绪：包里的 `AsrModelStore` 只按 `pack.id` 拼目录、
/// 只在那个目录里 stat 文件名，`AsrModelFile.url` 要到下载时才读——于是弹层会
/// 提示「需要下载」，点下去再拿 `file:` URL 去发 HTTP 请求。
///
/// [profile]：同一语言在视频与有声书上可以是两个包（日语：Parakeet / ReazonSpeech），
/// 按素材取包，否则视频的就绪判定与下载会落到有声书那个包的目录上。
Future<asr.AsrModelStore> openAsrModelStore(
  asr.AsrLanguage language,
  asr.AsrAudioProfile profile,
) => openAsrModelStoreForPack(asr.asrModelPackFor(language, profile: profile));

/// 打开**某个具体包**的模型目录（手动接入的本地包认用户自己的文件夹）。
///
/// 设置页一行一个包，同一语言可能有好几行（默认包、视频专用的 Parakeet、可选的
/// Kitsune、自带包），只有当前选中的那个才是 [openAsrModelStore] 给的；其余行
/// 按语言查会照抄选中包的状态，点下载 / 删除也落到选中包上。
Future<asr.AsrModelStore> openAsrModelStoreForPack(
  asr.AsrModelPack pack,
) async {
  final Directory? local = localAsrModelDirectory(pack);
  if (local != null) return asr.AsrModelStore(local, pack);
  return asr.AsrModelStore.openPack(pack);
}

/// 本机是否已下好（或手动接入了）任一语音模型包。老用户补 GPU 环境的判据
/// （`backfillGpuRuntimeForExistingModels`）。
///
/// 按注册表里的**每个包**查，而不是按「语言 → 当前选中的包」：只下过视频用的
/// Parakeet、或下了 Kitsune 却没选它的用户，按语言（有声书口径）查到的是另一个
/// 没下过的包，会被判成「没有模型」而漏补 GPU 环境。注册表在 `main()` 里
/// `loadAsrModelCatalog()` 之后才调这里，自带包也已在内。
Future<bool> hasDownloadedAsrModel() async {
  final Set<String> seen = <String>{};
  for (final asr.AsrModelPack pack in asr.asrModelRegistry.packs) {
    // 窄包置顶时同一个包会出现两次（同 id 同目录）。
    if (!seen.add(pack.id)) continue;
    final asr.AsrModelStore store = await openAsrModelStoreForPack(pack);
    if (asr.AsrEncoderVariant.values.any(store.isReady)) return true;
  }
  return false;
}

/// 本平台是否具备设备端转录能力（= 本地 ONNX Runtime 随包）。
///
/// 转录入口的显示与否由它决定（有声书导入弹层 ×2、设置页、阅读器 chrome）。
/// 抽包前这是 `AsrTranscriptionService.isSupported`，那个 static getter 现在读的是
/// 包里同名的平台闸门——两份实现逐字相同，这里再包一层只为**调用方零改动**。
bool get isAsrSupported => asr.isLocalOnnxRuntimeAvailable;
