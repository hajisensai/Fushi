/// 「本机 Irodori-TTS」的应用级门面：安装位置 / 端口 / 后端 / 模型 / 下载源的持久化 +
/// 安装器 + 服务进程，外加朗读时按需自动拉起服务。
///
/// 部署的是官方 `Aratako/Irodori-TTS-Server`（OpenAI 兼容），与所有者自己的有声书
/// 工作台（`IrodoriTtsDescriptor`，端口 7870）无关，两者并存。桌面三端提供
/// （uv 三端都有）；移动端没有入口。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/engine_notifier.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/local/irodori_batch_worker.dart';
import 'package:fushi_engine/tts/local/irodori_batch_worker_script.dart';
import 'package:fushi_engine/tts/local/irodori_local_package.dart';
import 'package:fushi_engine/tts/local/irodori_local_server.dart';
import 'package:fushi_engine/tts/local/local_service_process.dart';
import 'package:fushi_engine/tts/local/local_service_support.dart';
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;
import 'package:fushi_engine/foundation/storage_area.dart';

/// 持久化：`{dir, port, source, backend, model, owned}`（设备本地，不进同步 / 备份）。
const String kIrodoriLocalPrefKey = 'tts_irodori_local';

/// 官方默认端口（`IRODORI_PORT`）。
const int kIrodoriDefaultPort = 8088;

/// 不能用的端口：Irodori 工作台 7870、GPT-SoVITS 工作台 7871、GPT-SoVITS api_v2 9880。
const Set<int> kIrodoriReservedPorts = <int>{7870, 7871, 9880};

/// 端口能不能给本机 Irodori 用（非特权端口、不撞另外三个本机服务）。
bool irodoriPortAllowed(int port) =>
    port >= 1024 && port <= 65535 && !kIrodoriReservedPorts.contains(port);

class IrodoriLocalSettings {
  const IrodoriLocalSettings({
    this.dir,
    this.port = kIrodoriDefaultPort,
    this.source = IrodoriDownloadSource.huggingFace,
    this.backend,
    this.model = IrodoriModelChoice.small,
    this.owned = false,
  });

  /// 专属子目录（[kIrodoriInstallSubdir]）。null = 没装。
  final String? dir;
  final int port;
  final IrodoriDownloadSource source;

  /// 用户指定的 PyTorch 后端；null = 按显卡自动选（[irodoriBackendFor]）。
  final IrodoriTorchBackend? backend;
  final IrodoriModelChoice model;

  /// 是不是 app 装的（只有 app 装的才删文件）。
  final bool owned;

  IrodoriLocalSettings copyWith({
    String? dir,
    bool clearDir = false,
    int? port,
    IrodoriDownloadSource? source,
    IrodoriTorchBackend? backend,
    bool clearBackend = false,
    IrodoriModelChoice? model,
    bool? owned,
  }) => IrodoriLocalSettings(
    dir: clearDir ? null : (dir ?? this.dir),
    port: port ?? this.port,
    source: source ?? this.source,
    backend: clearBackend ? null : (backend ?? this.backend),
    model: model ?? this.model,
    owned: owned ?? this.owned,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    if (dir != null) 'dir': dir,
    'port': port,
    'source': source.name,
    if (backend != null) 'backend': backend!.name,
    'model': model.name,
    'owned': owned,
  };

  static T? _enum<T extends Enum>(List<T> values, Object? raw) =>
      values.where((T v) => v.name == raw).firstOrNull;

  static IrodoriLocalSettings fromJson(Object? raw) {
    if (raw is! Map) return const IrodoriLocalSettings();
    final Object? dir = raw['dir'];
    final Object? port = raw['port'];
    return IrodoriLocalSettings(
      dir: dir is String && dir.isNotEmpty ? dir : null,
      port: port is int && irodoriPortAllowed(port)
          ? port
          : kIrodoriDefaultPort,
      source:
          _enum(IrodoriDownloadSource.values, raw['source']) ??
          IrodoriDownloadSource.huggingFace,
      backend: _enum(IrodoriTorchBackend.values, raw['backend']),
      model:
          _enum(IrodoriModelChoice.values, raw['model']) ??
          IrodoriModelChoice.small,
      owned: raw['owned'] == true,
    );
  }
}

class IrodoriLocalEngine extends EngineChangeNotifier {
  IrodoriLocalEngine({
    required PrefStore prefs,
    required HttpClient Function() httpClientFactory,
    Future<Map<String, String>> Function()? childProxyEnvironment,
    IrodoriInstaller? installer,
    IrodoriLocalServer? server,
    IrodoriBatchWorker Function(Future<IrodoriBatchLaunch?> Function() launch)?
    batchWorkerFactory,
    this.catalog = kIrodoriCatalog,
    bool? supported,
  }) : _prefs = prefs,
       installer =
           installer ??
           IrodoriInstaller(
             httpClientFactory: httpClientFactory,
             catalog: catalog,
             childProxyEnvironment: childProxyEnvironment,
           ),
       server = server ?? IrodoriLocalServer(),
       isSupported = supported ?? platformSupported {
    batchWorker = (batchWorkerFactory ?? _defaultBatchWorker)(_batchLaunch);
    this.installer.addListener(notifyListeners);
    this.server.addListener(notifyListeners);
    batchWorker.addListener(notifyListeners);
  }

  static IrodoriBatchWorker _defaultBatchWorker(
    Future<IrodoriBatchLaunch?> Function() launch,
  ) => IrodoriBatchWorker(launch: launch);

  /// 桌面三端（有 uv 发行包、且有 PyTorch 轮子的架构）。不必先建实例就能判（设置页
  /// 可见性用它）。
  static bool get platformSupported =>
      (Platform.isWindows || Platform.isMacOS || Platform.isLinux) &&
      irodoriPlatformKey() != null;

  final PrefStore _prefs;
  final IrodoriCatalog catalog;
  final IrodoriInstaller installer;
  final IrodoriLocalServer server;
  final bool isSupported;

  /// 离线制作用的批处理 worker（v4-Large + 声音包），见 `irodori_batch_worker.dart`。
  late final IrodoriBatchWorker batchWorker;

  IrodoriLocalSettings get settings {
    final Object? raw = _prefs.getPref(kIrodoriLocalPrefKey, defaultValue: '');
    if (raw is! String || raw.isEmpty) return const IrodoriLocalSettings();
    try {
      return IrodoriLocalSettings.fromJson(jsonDecode(raw));
    } on FormatException {
      return const IrodoriLocalSettings();
    }
  }

  Future<void> _save(IrodoriLocalSettings next) async {
    await _prefs.setPref(kIrodoriLocalPrefKey, jsonEncode(next.toJson()));
    notifyListeners();
  }

  Future<void> setSource(IrodoriDownloadSource source) =>
      _save(settings.copyWith(source: source));

  /// null = 回到按显卡自动选。
  Future<void> setBackend(IrodoriTorchBackend? backend) => _save(
    backend == null
        ? settings.copyWith(clearBackend: true)
        : settings.copyWith(backend: backend),
  );

  /// 换模型：服务在跑就先停（下次启动加载新模型）；新模型没下过时 [isInstalled] 变
  /// false，页面给「下载并安装」补下。
  Future<void> setModel(IrodoriModelChoice model) async {
    if (model == settings.model) return;
    _autoStartBlocked = false;
    if (server.phase != LocalServicePhase.stopped) await server.stop();
    await _save(settings.copyWith(model: model));
  }

  /// 改端口（不合法返回 false 不保存）。服务在跑就先停。
  Future<bool> setPort(int port) async {
    if (!irodoriPortAllowed(port)) return false;
    _autoStartBlocked = false;
    if (server.phase != LocalServicePhase.stopped) await server.stop();
    await _save(settings.copyWith(port: port));
    return true;
  }

  /// 朗读时自动拉起失败过一次就不再自动重拉，直到用户有所动作（手动启动、重装、改
  /// 端口 / 模型）。
  bool _autoStartBlocked = false;
  bool get autoStartBlocked => _autoStartBlocked;

  /// 记录的安装里 [model] 那一代环境的目录布局（不管装没装完）；没装 / 清单里没有
  /// 这一代返回 null。
  IrodoriInstallLayout? _recordedLayoutFor(IrodoriModelChoice model) {
    final String? dir = settings.dir;
    final IrodoriManifest? manifest = catalog.manifestFor(model);
    return dir == null || manifest == null
        ? null
        : IrodoriInstallLayout(dir, environment: manifest);
  }

  /// [layout] 那一代的 Python 环境能用（与安装器同一判据，见
  /// [IrodoriInstallLayout.environmentIssue]）。
  bool _environmentReadyAt(IrodoriInstallLayout layout) =>
      layout.environmentIssue(catalog) == null;

  /// 所选模型那一代的 Python 环境为什么不能用；能用 / 没有安装记录返回 null（没有记录
  /// 时页面给的是首次安装，不是修复）。
  IrodoriEnvironmentIssue? get environmentIssue =>
      _recordedLayoutFor(settings.model)?.environmentIssue(catalog);

  /// 所选模型那一代的 Python 环境装好了（不管模型下没下）。
  bool get environmentReady {
    final IrodoriInstallLayout? layout = _recordedLayoutFor(settings.model);
    return layout != null && _environmentReadyAt(layout);
  }

  /// [model] 能不能直接起服务：它那一代的环境好了、它与编解码器都在。返回那一代的
  /// 布局；否则 null。
  IrodoriInstallLayout? _readyLayoutFor(IrodoriModelChoice model) {
    final IrodoriInstallLayout? recorded = _recordedLayoutFor(model);
    final IrodoriModelRepo? repo = catalog.modelRepo(model);
    if (recorded == null || repo == null || !_environmentReadyAt(recorded)) {
      return null;
    }
    if (!recorded.hasModel(repo) ||
        !recorded.hasModel(recorded.environment.codec)) {
      return null;
    }
    return recorded;
  }

  /// 可用的安装：所选模型那一代的环境好了、所选模型与编解码器都在。没装 / 被删 /
  /// 换了没下过的模型（或没装过的那一代）返回 null。
  IrodoriInstallLayout? get layout => _readyLayoutFor(settings.model);

  bool get isInstalled => layout != null;

  /// 批处理 worker 能不能用：v4-Large 那一代的环境装好、v4-Large 与编解码器都已下载
  /// （与当前给服务端选的模型无关——下过 v4-Large 再切到别的模型，worker 照样能用）。
  bool get batchModelReady => _readyLayoutFor(IrodoriModelChoice.large) != null;

  /// worker 的启动参数；没装好返回 null。显存只够一个模型实例，所以拉起 worker 前
  /// 先停掉本机托管的服务端（朗读再用到时服务端会按需自动拉起）。
  Future<IrodoriBatchLaunch?> _batchLaunch() async {
    if (!isSupported) return null;
    final IrodoriInstallLayout? layout = _readyLayoutFor(
      IrodoriModelChoice.large,
    );
    if (layout == null) return null;
    if (server.phase != LocalServicePhase.stopped) await server.stop();
    final String script = await writeIrodoriBatchWorkerScript(layout);
    return irodoriBatchLaunch(
      layout: layout,
      script: script,
      large: catalog.modelRepo(IrodoriModelChoice.large)!,
      codec: layout.environment.codec,
      source: settings.source,
    );
  }

  /// 已装的后端（所选模型那一代的状态文件里记的；那一代没装过就看另一代）；都没装
  /// 返回 null。
  IrodoriTorchBackend? get installedBackend {
    final IrodoriModelChoice selected = settings.model;
    final List<IrodoriModelChoice> order = <IrodoriModelChoice>[
      selected,
      for (final IrodoriModelChoice m in IrodoriModelChoice.values)
        if (m.generation != selected.generation) m,
    ];
    for (final IrodoriModelChoice m in order) {
      final IrodoriTorchBackend? backend = _recordedLayoutFor(
        m,
      )?.readState()?.backend;
      if (backend != null) return backend;
    }
    return null;
  }

  /// 本机托管的服务端此刻跑的（或下次按需拉起会跑的）那一代：[endpoint] 指向本机
  /// 托管的端口、且有一份 app 装的安装时，就是所选模型的代际；否则 null（地址不是
  /// 本机托管的，服务端代际由预设自己说了算）。
  IrodoriServerModelVersion? managedGenerationFor(String endpoint) {
    if (!isSupported || settings.dir == null) return null;
    if (!localServiceEndpointIsManaged(endpoint, settings.port)) return null;
    return settings.model.generation;
  }

  /// 「删除」会不会真删文件：只有 app 装的、且记录的是专属子目录时才会。
  bool get canDeleteFiles {
    final IrodoriLocalSettings current = settings;
    final String? dir = current.dir;
    return current.owned &&
        dir != null &&
        p.basename(dir) == kIrodoriInstallSubdir;
  }

  /// 服务地址（预设里填它）。
  String get endpoint => 'http://127.0.0.1:${settings.port}';

  /// 默认安装位置：数据目录下（用户可在安装前换到空间大的盘）。
  static String defaultInstallDir(Directory supportRoot) =>
      EngineStorageArea.irodoriTts.pathUnder(supportRoot.path);

  /// 下载并安装到 [installDir] 下的专属子目录。[backend] 为 null 时用设置里的（再没有
  /// 就由调用方先按显卡定好再传）。已装好的部分跳过（换模型 = 只补下模型）。
  /// 撤销正占用时排在它之后执行。
  Future<bool> install({
    required String installDir,
    required IrodoriTorchBackend backend,
  }) async {
    // 已有安装在跑：不停服务、不改记录（它会把在途安装的目录记录覆盖掉）。
    if (installer.isBusy) return false;
    return installer.commandVersion.advanceThen(
      () => _install(installDir: installDir, backend: backend),
    );
  }

  Future<bool> _install({
    required String installDir,
    required IrodoriTorchBackend backend,
  }) async {
    if (installer.isBusy) return false;
    final int version = installer.commandVersion.revision;
    _autoStartBlocked = false;
    // 换后端要重建 .venv：服务在用它，先停。
    if (server.phase != LocalServicePhase.stopped) await server.stop();
    final String root = irodoriPackageDir(installDir);
    if (version != installer.commandVersion.revision) return false;
    final bool ok = await installer.install(
      root: root,
      backend: backend,
      model: settings.model,
      source: settings.source,
    );
    // 失败也记下目录：下到一半的东西在专属子目录里，「删除」要能找到它清掉。
    await _save(settings.copyWith(dir: root, owned: true));
    return ok;
  }

  /// 停服务并忘掉安装；[deleteFiles] 且是 app 装的才真删——整个专属子目录（uv、
  /// Python、缓存、环境、模型、上传的声音）一起删。撤销正占用时排在它之后执行。
  Future<void> remove({required bool deleteFiles}) => installer.commandVersion
      .advanceThen(() => _remove(deleteFiles: deleteFiles));

  Future<void> _remove({required bool deleteFiles}) async {
    await installer.cancelAndWait();
    await batchWorker.stop();
    await server.stop();
    _autoStartBlocked = false;
    final IrodoriLocalSettings current = settings;
    final String? dir = current.dir;
    if (deleteFiles && canDeleteFiles && dir != null) {
      await deleteLocalInstallDir(dir);
    }
    await _save(current.copyWith(clearDir: true, owned: false));
  }

  /// 服务的启动参数（与官方 `uv run --no-sync python -m irodori_openai_tts --host
  /// --port` 等价：直接用 `.venv` 里的解释器，不经 uv）。
  /// [layout] 是所选模型那一代的环境（[layout] getter 给的那份）。
  LocalServiceLaunchSpec launchSpec(IrodoriInstallLayout layout) {
    final IrodoriLocalSettings s = settings;
    final IrodoriModelRepo model = layout.environment.models[s.model]!;
    final IrodoriModelRepo codec = layout.environment.codec;
    return LocalServiceLaunchSpec(
      executable: layout.venvPython,
      arguments: <String>[
        '-m',
        'irodori_openai_tts',
        '--host',
        '127.0.0.1',
        '--port',
        '${s.port}',
      ],
      workingDirectory: layout.serverDir,
      port: s.port,
      environment: irodoriServerEnvironment(
        layout: layout,
        model: model,
        codec: codec,
        port: s.port,
        source: s.source,
      ),
    );
  }

  /// 用户手动启动（同时解除自动拉起的失败暂停）。
  Future<bool> start() {
    _autoStartBlocked = false;
    return _launch();
  }

  /// worker 在加载、跑任务或有任务排队：这时服务端不能起。
  bool get _batchWorkerHoldsGpu =>
      batchWorker.isBusy || batchWorker.phase == IrodoriBatchPhase.starting;

  Future<bool> _launch() async {
    final IrodoriInstallLayout? found = layout;
    if (found == null) return false;
    // 显存只够放一个模型实例：与 [_batchLaunch]（拉 worker 前停服务端）对称，worker
    // 正在加载或跑任务时不抢（返回 false，不记成服务端失败）；空闲的 worker 先停掉。
    if (_batchWorkerHoldsGpu) return false;
    if (batchWorker.phase != IrodoriBatchPhase.stopped) {
      await batchWorker.stop();
      // 等 worker 退出的这段时间里可能又来了批量任务、worker 重新拉起（它那边看到服务
      // 端还停着，不会去停它）：再判一次，否则两边都会起来抢显存。之后到
      // [IrodoriLocalServer.start] 同步置 starting 之间没有 await，不会再漏。
      if (_batchWorkerHoldsGpu) return false;
    }
    return server.start(launchSpec(found));
  }

  Future<void> stop() => server.stop();

  /// 退出 app 时调用：停服务，并取消进行中的安装（uv 子进程一并杀掉）。
  Future<void> shutdown() async {
    await installer.cancel();
    await batchWorker.stop();
    await server.stop();
  }

  /// 朗读要用 [endpoint] 时调用：它指向本机托管的端口、app 有这份安装，就把服务拉起来
  /// 并等就绪；起不来 / 环境要修 / 正在安装时抛任务级
  /// [TtsFailureCode.localServiceUnavailable]（[ensureManagedLocalService]）。与本机
  /// 托管无关的地址、app 没装过（端口上是用户自己的服务）什么都不做。
  Future<void> ensureRunningFor(String endpoint) async {
    if (!isSupported || settings.dir == null || server.isRunning) return;
    if (!localServiceEndpointIsManaged(endpoint, settings.port)) return;
    final IrodoriEnvironmentIssue? issue = environmentIssue;
    await ensureManagedLocalService(
      server: server,
      port: settings.port,
      blockedReason: installer.isBusy
          ? kLocalServiceBlockedInstalling
          : issue != null
          ? issue.name
          : !isInstalled
          ? kLocalServiceBlockedNotInstalled
          : _autoStartBlocked
          ? localServiceFailureReason(server)
          : null,
      launch: _launch,
      onFailed: () => _autoStartBlocked = true,
    );
  }

  @override
  void dispose() {
    installer.removeListener(notifyListeners);
    server.removeListener(notifyListeners);
    batchWorker.removeListener(notifyListeners);
    batchWorker.dispose();
    server.dispose();
    installer.dispose();
    super.dispose();
  }
}

/// 服务进程的环境变量（纯函数，测试直接调）。全部走官方 `IRODORI_*` 配置项：
/// 模型以本地路径给出（app 已下好、校验过），声音目录在专属目录里，启动时就把模型
/// 读进来（端口能答 = 就绪）；HF 缓存与镜像只剩水印模型这类小文件会用到。
Map<String, String> irodoriServerEnvironment({
  required IrodoriInstallLayout layout,
  required IrodoriModelRepo model,
  required IrodoriModelRepo codec,
  required int port,
  required IrodoriDownloadSource source,
}) {
  IrodoriPinnedFile file(IrodoriModelRepo repo, String path) =>
      repo.files.firstWhere((IrodoriPinnedFile f) => f.path == path);
  return <String, String>{
    'IRODORI_HOST': '127.0.0.1',
    'IRODORI_PORT': '$port',
    'IRODORI_HF_CHECKPOINT': model.repo,
    'IRODORI_CHECKPOINT': layout.modelFile(
      model,
      file(model, 'model.safetensors'),
    ),
    'IRODORI_CODEC_REPO': layout.modelFile(codec, file(codec, 'weights.pth')),
    'IRODORI_MODEL_DEVICE': 'auto',
    'IRODORI_CODEC_DEVICE': 'auto',
    'IRODORI_VOICES_DIR': layout.voicesDir,
    'IRODORI_PRELOAD': 'true',
    'IRODORI_MAX_CONCURRENT_SYNTHESIS': '1',
    'IRODORI_DEFAULT_RESPONSE_FORMAT': 'wav',
    'HF_HOME': layout.hfHome,
    'HF_ENDPOINT': irodoriHfEndpoint(source),
    'HF_HUB_DISABLE_TELEMETRY': '1',
    // 中文 Windows 控制台是 GBK：日文日志 / 文本会让 print 直接抛错（GPT-SoVITS 的
    // 经验），一律 UTF-8。用户环境里的 PYTHONPATH / PYTHONHOME 不带进来（空值
    // Python 视同未设）。
    'PYTHONUTF8': '1',
    'PYTHONIOENCODING': 'utf-8',
    'PYTHONNOUSERSITE': '1',
    'PYTHONPATH': '',
    'PYTHONHOME': '',
  };
}

/// 把 worker 脚本写进 `<root>/worker/`（内容相同就不重写）。返回脚本路径。
Future<String> writeIrodoriBatchWorkerScript(
  IrodoriInstallLayout layout,
) async {
  final File file = File(
    p.join(layout.root, 'worker', kIrodoriBatchWorkerScriptName),
  );
  if (!await file.exists() ||
      await file.readAsString() != kIrodoriBatchWorkerScript) {
    await file.parent.create(recursive: true);
    await file.writeAsString(kIrodoriBatchWorkerScript, flush: true);
  }
  return file.path;
}

/// worker 的启动参数（纯函数，测试直接调）：`.venv` 解释器 + 脚本 + 本地模型路径；
/// 环境变量沿用服务端那一套（UTF-8、不带用户的 PYTHONPATH、HF 缓存在专属目录），再加
/// `IRODORI_SDPA_CUDNN=0`。
IrodoriBatchLaunch irodoriBatchLaunch({
  required IrodoriInstallLayout layout,
  required String script,
  required IrodoriModelRepo large,
  required IrodoriModelRepo codec,
  required IrodoriDownloadSource source,
}) {
  IrodoriPinnedFile file(IrodoriModelRepo repo, String path) =>
      repo.files.firstWhere((IrodoriPinnedFile f) => f.path == path);
  return IrodoriBatchLaunch(
    executable: layout.venvPython,
    arguments: <String>[
      '-X',
      'utf8',
      '-u',
      script,
      '--checkpoint',
      layout.modelFile(large, file(large, 'model.safetensors')),
      '--codec',
      layout.modelFile(codec, file(codec, 'weights.pth')),
      '--device',
      'auto',
    ],
    workingDirectory: p.dirname(script),
    environment: <String, String>{
      'IRODORI_SDPA_CUDNN': '0',
      'HF_HOME': layout.hfHome,
      'HF_ENDPOINT': irodoriHfEndpoint(source),
      'HF_HUB_DISABLE_TELEMETRY': '1',
      'PYTHONUTF8': '1',
      'PYTHONIOENCODING': 'utf-8',
      'PYTHONNOUSERSITE': '1',
      'PYTHONPATH': '',
      'PYTHONHOME': '',
    },
  );
}

/// 注册表里替换 [IrodoriServerTtsDescriptor] 的版本：合成 / 列声音前先确保本机
/// 托管的服务在跑。id 与参数表与原描述符相同。
///
/// 指向本机托管服务的预设，服务端的真实代际是引擎里所选的模型
/// （[IrodoriLocalEngine.managedGenerationFor]），不是预设里记的：用户建好声音后
/// 还能在 v4 / v5 之间换本机模型。所以合成、参数取舍（[paramApplies]）与缓存身份都按
/// [effectivePreset]——代际换成服务端此刻跑的那一代——来算，请求契约与缓存键跟着
/// 跑着的服务走。别的地址原样按预设。
class AutoStartIrodoriServerTtsDescriptor extends IrodoriServerTtsDescriptor {
  const AutoStartIrodoriServerTtsDescriptor(this.engine);

  final IrodoriLocalEngine engine;

  /// 缓存身份里记本机模型的键（只对本机托管的地址）。
  static const String localModelIdentityKey = 'local_model';

  static String _endpointOf(TtsVoicePreset preset) => preset.param(
    IrodoriServerTtsDescriptor.endpointKey,
    fallback: IrodoriServerTtsDescriptor.defaultEndpoint,
  );

  /// 实际生效的预设：指向本机托管服务时 [IrodoriServerTtsDescriptor.modelVersionKey]
  /// 换成服务端的代际；其余原样。
  TtsVoicePreset effectivePreset(TtsVoicePreset preset) {
    final IrodoriServerModelVersion? running = engine.managedGenerationFor(
      _endpointOf(preset),
    );
    if (running == null ||
        preset.param(IrodoriServerTtsDescriptor.modelVersionKey) ==
            running.name) {
      return preset;
    }
    return preset.copyWith(
      params: <String, String>{
        ...preset.params,
        IrodoriServerTtsDescriptor.modelVersionKey: running.name,
      },
    );
  }

  @override
  bool paramApplies(TtsVoicePreset preset, String key) =>
      super.paramApplies(effectivePreset(preset), key);

  @override
  String? managedParamValue(TtsVoicePreset preset, String key) =>
      key == IrodoriServerTtsDescriptor.modelVersionKey
      ? engine.managedGenerationFor(_endpointOf(preset))?.name
      : super.managedParamValue(preset, key);

  /// 本机托管的地址再加上所选模型：同一代里的模型（v4.1 Small / MF / v4 Large）请求
  /// 契约相同，但出来的声音不同，换模型后不能复用另一个模型合成的缓存。默认模型
  /// （[IrodoriModelChoice.small]，加这一项之前所有本机缓存都按它记）不写，已合成的
  /// 缓存继续命中。
  @override
  Map<String, Object?> audioIdentity(TtsVoicePreset preset) {
    final Map<String, Object?> identity = super.audioIdentity(
      effectivePreset(preset),
    );
    if (engine.managedGenerationFor(_endpointOf(preset)) != null) {
      final IrodoriModelChoice model = engine.settings.model;
      if (model != IrodoriModelChoice.small) {
        identity[localModelIdentityKey] = model.cliName;
      }
    }
    return identity;
  }

  @override
  TtsProvider create(TtsVoicePreset preset, TtsHost host) =>
      AutoStartTtsProvider(
        super.create(effectivePreset(preset), host),
        () => engine.ensureRunningFor(_endpointOf(preset)),
      );
}
