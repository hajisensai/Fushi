/// 本机部署官方 Irodori-TTS-Server（`Aratako/Irodori-TTS-Server`）的清单、目录布局与
/// 安装器（下载 uv → 取源码 → 受管 Python → 按官方 `uv.lock` 装依赖 → 下模型）。
///
/// 事实（2026-10-16 读上游核实，见 `docs/specs/2026-10-11-tts-pipeline.md` §本机 Irodori）：
/// - 官方装法是 `uv sync --extra cu128|rocm|cpu` + `uv run --no-sync python -m
///   irodori_openai_tts`；`torch>=2.10,<2.11`。三个 extra 互斥；cpu 在 macOS 落到
///   PyPI 的 torch（MPS）。
/// - 依赖里有三个 **git 依赖**（`irodori-tts`、它带的 `dacvae` 与 `silentcipher`），
///   uv 取 git 依赖**必须调用系统 git**（实测：没装 git 报「Git executable not
///   found」）。所以这里不让 uv 去 clone：三个仓库按 `uv.lock` 里钉死的 commit 下
///   GitHub 源码 zip（sha256 校验），`uv export --frozen` 导出锁定的依赖清单（带
///   哈希），把那三行 git 地址换成本地目录，再 `uv pip sync` 装进 `.venv`——版本与
///   哈希全部来自官方锁文件，只是取源码不经 git。
/// - 模型在启动前由本 app 下载（可续传、可显示进度、sha256 校验），以本地路径交给
///   服务（`IRODORI_CHECKPOINT` / `IRODORI_CODEC_REPO`），服务首次加载不再去 HF 拉。
/// - uv、受管 Python、uv 缓存、虚拟环境、模型、上传的声音全在一个专属目录里，删除就是
///   整目录删掉；不写 PATH / 注册表（`--no-bin --no-registry`），不碰系统 Python。
///
/// 两代服务端并存（2026-12-09 读上游核实）：上游服务端自 `a469e35`（2026-12-07）起
/// 只认 v5 权重，v4 权重要用那之前的服务端。所以每一代是一份独立的环境清单
/// （[IrodoriManifest]：服务端 commit、锁定的 git 依赖、Python 版本、本代的模型），
/// 各有自己的源码、`.venv` 与状态文件（[IrodoriInstallLayout.environment]）；uv、
/// uv 缓存、受管 Python、模型目录（编解码器两代同一 revision，只下一份）与上传的声音
/// 两代共用。同一时刻只跑一个服务，所选模型的代际决定起哪一代（[IrodoriCatalog]）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart'
    show FfcZipEntry, FfcZipReader;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:fushi_engine/foundation/engine_notifier.dart';
import 'package:fushi_engine/model_assets/model_write_revision.dart';
import 'package:fushi_engine/tts/local/local_service_support.dart';
import 'package:fushi_engine/tts/providers/irodori_server_tts_provider.dart';
import 'package:fushi_engine/utils/misc/helper_process_registry.dart';
import 'package:fushi_engine/utils/misc/resumable_downloader.dart';
import 'package:fushi_engine/utils/net/download_failure.dart';
import 'package:path/path.dart' as p;

/// PyTorch 后端（官方 `pyproject.toml` 的三个互斥 extra）。
enum IrodoriTorchBackend { cu128, rocm, cpu }

/// 模型：官方 v4.1 Small（MF = MeanFlow，4 步采样，CPU 上快得多）、v4 Large 与
/// v5 Small。持久化值是 [name]（设置里的 `model`）。
///
/// [large] 是声音包（LoRA + 多段参考音频）的底模，约 13 GB，要大显存独显；漫画 / 小说
/// 有声书的离线制作（批处理 worker，`irodori_batch_worker.dart`）只认它。
///
/// 每个模型属于一代服务端（[generation]）：v5 的权重只有 v5 的服务端能加载，所以选它
/// 就是选那一代的环境（[IrodoriCatalog.manifestFor]）。
enum IrodoriModelChoice {
  small(IrodoriServerModelVersion.v4),
  smallMeanFlow(IrodoriServerModelVersion.v4),
  large(IrodoriServerModelVersion.v4),
  v5Small(IrodoriServerModelVersion.v5);

  const IrodoriModelChoice(this.generation);

  /// 加载它的服务端代际（= 服务端认的请求契约，见 [IrodoriServerModelVersion]）。
  final IrodoriServerModelVersion generation;

  /// CLI / 互联用的名字（`models download irodori --model <cliName>`）。改名会破坏
  /// 已写好的脚本：只加不改。
  String get cliName => switch (this) {
    small => 'small',
    smallMeanFlow => 'mf',
    large => 'large',
    v5Small => 'v5-small',
  };

  /// [cliName] 与它的别名（大小写不敏感）→ 模型；认不出返回 null。
  static IrodoriModelChoice? parseCliName(String raw) =>
      switch (raw.trim().toLowerCase()) {
        'small' || 'v4.1-small' => small,
        'mf' || 'small-mf' || 'v4.1-small-mf' => smallMeanFlow,
        'large' || 'v4-large' => large,
        'v5-small' || 'v5' => v5Small,
        _ => null,
      };
}

/// 模型下载源。hf-mirror.com 只是国内镜像，从境外出口访问会 308 回 huggingface.co。
enum IrodoriDownloadSource { huggingFace, hfMirror }

String irodoriHfEndpoint(IrodoriDownloadSource source) => switch (source) {
  IrodoriDownloadSource.huggingFace => 'https://huggingface.co',
  IrodoriDownloadSource.hfMirror => 'https://hf-mirror.com',
};

/// 一个钉死摘要的文件。
class IrodoriPinnedFile {
  const IrodoriPinnedFile({
    required this.path,
    required this.size,
    required this.sha256,
  });

  /// 仓库内相对路径（`/` 分隔）。
  final String path;
  final int size;
  final String sha256;
}

/// 一个钉死 commit 的 HF 模型仓库。
class IrodoriModelRepo {
  const IrodoriModelRepo({
    required this.repo,
    required this.revision,
    required this.files,
  });

  final String repo;
  final String revision;
  final List<IrodoriPinnedFile> files;

  /// 本地目录名（仓库名，`Aratako/Foo` → `Foo`）。
  String get dirName => repo.split('/').last;

  int get totalBytes =>
      files.fold<int>(0, (int sum, IrodoriPinnedFile f) => sum + f.size);

  Uri url(IrodoriDownloadSource source, IrodoriPinnedFile file) => Uri.parse(
    '${irodoriHfEndpoint(source)}/$repo/resolve/$revision/'
    '${file.path.split('/').map(Uri.encodeComponent).join('/')}',
  );
}

/// 一个钉死 commit 的 GitHub 源码 zip。
class IrodoriSourceArchive {
  const IrodoriSourceArchive({
    required this.repo,
    required this.commit,
    required this.dirName,
    required this.size,
    required this.sha256,
    this.lockedRequirement,
  });

  /// `owner/name`。
  final String repo;
  final String commit;

  /// 解到 `src/` 下的目录名。
  final String dirName;
  final int size;
  final String sha256;

  /// `uv export` 里这个 git 依赖的原样一行（`name @ git+url@commit`）；null = 不是
  /// 依赖（服务本体）。
  final String? lockedRequirement;

  /// 依赖名（`lockedRequirement` 的 `@` 前一段）。
  String? get packageName => lockedRequirement?.split(' @ ').first.trim();

  Uri get url => Uri.parse('https://codeload.github.com/$repo/zip/$commit');
}

/// uv 的一个发行包。
class IrodoriUvAsset {
  const IrodoriUvAsset({
    required this.name,
    required this.size,
    required this.sha256,
  });

  final String name;
  final int size;
  final String sha256;

  bool get isZip => name.endsWith('.zip');
}

/// uv 的一个钉死版本（两代环境共用一份 uv，见 [IrodoriCatalog.uv]）。
class IrodoriUvRelease {
  const IrodoriUvRelease({required this.version, required this.assets});

  final String version;

  /// [Abi] 名 → 发行包。
  final Map<String, IrodoriUvAsset> assets;

  Uri url(IrodoriUvAsset asset) => Uri.parse(
    'https://github.com/astral-sh/uv/releases/download/$version/${asset.name}',
  );
}

/// 一代服务端的环境清单：要下的每一样东西都钉了版本与 sha256。测试注入小清单。
class IrodoriManifest {
  const IrodoriManifest({
    required this.generation,
    required this.environmentSubdir,
    required this.pythonVersion,
    required this.pythonRelease,
    required this.server,
    required this.dependencies,
    required this.models,
    required this.codec,
  });

  /// 这一代服务端认的请求契约；[models] 里只放这一代的模型。
  final IrodoriServerModelVersion generation;

  /// 本代的源码 / `.venv` / 状态文件放在专属目录下哪个子目录（[IrodoriInstallLayout]）；
  /// 空串 = 专属目录本身（v4 最早就装在那里，路径冻结不追改）。
  final String environmentSubdir;

  /// 官方 `.python-version`（次版本，如 `3.12`）。环境指纹按它算：钉死的 uv 只会把它
  /// 解析成 [pythonRelease] 这一个补丁版本，所以两者对指纹是同一回事。
  final String pythonVersion;

  /// 钉死的 uv 把 [pythonVersion] 解析成的补丁版本（`uv python list <次版本>
  /// --only-downloads` 的最高一项）。`uv python install` 与 `uv venv` 都按它要解释器，
  /// 不按次版本要：uv 对「只写次版本」的请求会让 `.venv` 经它建的次版本目录链接
  /// （Windows 上是 junction，`cpython-3.12-windows-x86_64-none`）找基础解释器——
  /// `.venv\Scripts\python.exe` 里写死的、`pyvenv.cfg` 的 `home` 都指向那个链接。开了
  /// RedirectionGuard 的进程树（例如被 Inno 安装器拉起的 app）拒走非管理员建的
  /// junction，venv 启动器就报 `uv trampoline failed to spawn Python child process`
  /// 起不来（BUG-6366）。要补丁版本时 uv 直接用
  /// 补丁目录，环境不经任何链接（已装的旧环境走不走得通由
  /// [IrodoriInstallLayout.environmentIssue] 判）。
  final String pythonRelease;
  final IrodoriSourceArchive server;

  /// 锁文件里的 git 依赖（不经 git 取源码）。
  final List<IrodoriSourceArchive> dependencies;
  final Map<IrodoriModelChoice, IrodoriModelRepo> models;
  final IrodoriModelRepo codec;
}

/// app 部署的全部东西：共用的 uv + 每一代服务端一份环境清单。
class IrodoriCatalog {
  const IrodoriCatalog({required this.uv, required this.generations});

  final IrodoriUvRelease uv;
  final Map<IrodoriServerModelVersion, IrodoriManifest> generations;

  /// [model] 所在那一代的环境；清单里没有这一代返回 null。
  IrodoriManifest? manifestFor(IrodoriModelChoice model) =>
      generations[model.generation];

  /// [model] 的钉死仓库；清单里没有返回 null。
  IrodoriModelRepo? modelRepo(IrodoriModelChoice model) =>
      manifestFor(model)?.models[model];

  /// 环境指纹：任何决定这一代 `.venv` 内容的东西变了，已装的这一代环境就作废重装
  /// （另一代不受影响）。
  String environmentRevision(IrodoriManifest manifest) => <String>[
    uv.version,
    manifest.pythonVersion,
    manifest.server.commit,
    for (final IrodoriSourceArchive d in manifest.dependencies) d.commit,
  ].join('|');
}

/// 正式清单。
const IrodoriCatalog kIrodoriCatalog = IrodoriCatalog(
  uv: kIrodoriUv,
  generations: <IrodoriServerModelVersion, IrodoriManifest>{
    IrodoriServerModelVersion.v4: kIrodoriV4Manifest,
    IrodoriServerModelVersion.v5: kIrodoriV5Manifest,
  },
);

/// 2026-10-16 钉死的 uv。
const IrodoriUvRelease kIrodoriUv = IrodoriUvRelease(
  version: '0.12.21',
  assets: <String, IrodoriUvAsset>{
    'windows_x64': IrodoriUvAsset(
      name: 'uv-x86_64-pc-windows-msvc.zip',
      size: 17992232,
      sha256:
          '5d223efa0bf00208c3853246af09420419dfbd352536aa6bb8163d6170e23890',
    ),
    'macos_arm64': IrodoriUvAsset(
      name: 'uv-aarch64-apple-darwin.tar.gz',
      size: 17001427,
      sha256:
          'b88bda573e566ef9bced66b155fe0408626fbbc053aee1c30ba686f0728c9447',
    ),
    'linux_x64': IrodoriUvAsset(
      name: 'uv-x86_64-unknown-linux-gnu.tar.gz',
      size: 19782662,
      sha256:
          '23f02075b652bb1df64178cfae41b5caf160822e720e2663568f3f5d63bc52c0',
    ),
    'linux_arm64': IrodoriUvAsset(
      name: 'uv-aarch64-unknown-linux-gnu.tar.gz',
      size: 18943621,
      sha256:
          '030b69227b40af8c1981b7301793dc66e71ed3c796ea8688209dd268bd91ec51',
    ),
  },
);

/// v4 服务端（上游 Irodori-TTS-Server main 61012c7，2026-09-13；2026-10-16 钉死）。
/// 声音包与批处理 worker 也跑在这一代的 `.venv` 里（v4-Large + LoRA）。
const IrodoriManifest kIrodoriV4Manifest = IrodoriManifest(
  generation: IrodoriServerModelVersion.v4,
  environmentSubdir: '',
  pythonVersion: '3.10',
  pythonRelease: '3.10.21',
  server: IrodoriSourceArchive(
    repo: 'Aratako/Irodori-TTS-Server',
    commit: '61012c760f22f7b4a6c21c5c5f8f9e148120b6f9',
    dirName: 'server',
    size: 403358,
    sha256: '31266fb1c4bb458a74147bf297d5de5e75ed837c9035fe648c70ab5c181de139',
  ),
  dependencies: <IrodoriSourceArchive>[
    IrodoriSourceArchive(
      repo: 'Aratako/Irodori-TTS',
      // v4 基线之后仅引入批量采样与跨请求推理。服务端 uv.lock 仍指向原基线，
      // lockedRequirement 必须匹配其导出行，安装时才会替换成本地校验过的源码。
      commit: 'd03a5670400efbc1c41f029a9952ef55a8767b2e',
      dirName: 'irodori-tts',
      size: 538347,
      sha256:
          'f4903dce7a45631ec3df408559299581d116aac336a4f77bbec080ea2335d6d4',
      lockedRequirement:
          'irodori-tts @ git+https://github.com/Aratako/Irodori-TTS.git'
          '@89f9d8fbd4d51ea019867ee1197725ede1df13c5',
    ),
    _kDacvaeSource,
    _kSilentcipherSource,
  ],
  models: <IrodoriModelChoice, IrodoriModelRepo>{
    IrodoriModelChoice.small: IrodoriModelRepo(
      repo: 'Aratako/Irodori-TTS-v4.1-Small',
      revision: '2b28324dc263ed5e6638b3cf3dd94c82ead07b4b',
      files: <IrodoriPinnedFile>[
        IrodoriPinnedFile(
          path: 'model.safetensors',
          size: 3064295596,
          sha256:
              'c85de88c01700cb53538e706f128ebcb1b8513ad21d7d0e75f58bc82cdbf89f6',
        ),
        _kTokenizerJson,
        _kTokenizerConfig,
      ],
    ),
    IrodoriModelChoice.smallMeanFlow: IrodoriModelRepo(
      repo: 'Aratako/Irodori-TTS-v4.1-Small-MF',
      revision: 'ccc78f5d480b6e51b69b2d5042a14c4da04fea6e',
      files: <IrodoriPinnedFile>[
        IrodoriPinnedFile(
          path: 'model.safetensors',
          size: 3093131788,
          sha256:
              'a3f204b3ee06058f4e639a1af38408e7e3af5b6c75176897ecb8bfaaebb4fd54',
        ),
        _kTokenizerJson,
        _kTokenizerConfig,
      ],
    ),
    // 2026-11-17 按 HF API 树核对体积与 LFS sha256（tokenizer_config.json 不是 LFS
    // 文件，摘要是本机已下好的同一 revision 文件算的）。
    IrodoriModelChoice.large: IrodoriModelRepo(
      repo: 'Aratako/Irodori-TTS-v4-Large',
      revision: '2e0c55428ce97268a507f1feeb2478f8d9148e8b',
      files: <IrodoriPinnedFile>[
        IrodoriPinnedFile(
          path: 'model.safetensors',
          size: 13152893348,
          sha256:
              '0f3de3cdcb8cb82ac2d0089f2c051ab99e12eb7270625d06e3d1d303bad9e63c',
        ),
        IrodoriPinnedFile(
          path: 'tokenizer/tokenizer.json',
          size: 33384387,
          sha256:
              'f5b325224482ec441ec5fbe2a5ac08c3758e0f9605f6e54368e31f736fcfb01d',
        ),
        IrodoriPinnedFile(
          path: 'tokenizer/tokenizer_config.json',
          size: 802,
          sha256:
              '1007769ea58b3c60a23a2ec21d99625f3433a18913492b9a7ea525759e312713',
        ),
      ],
    ),
  },
  codec: _kCodec,
);

/// v5 服务端（上游 Irodori-TTS-Server 28e9695，2026-12-08；2026-12-09 按 GitHub
/// 源码 zip 与 HF API 树核对体积 / sha256）。`pyproject.toml` 要 Python ≥3.12
/// （`.python-version` = 3.12）；`uv.lock` 钉 irodori-tts 8761685，dacvae /
/// silentcipher 与 v4 同一 commit。torch 仍是 2.10（三端都有 cp312 轮子），extra 多了
/// 纯 Python 的 torchao。
const IrodoriManifest kIrodoriV5Manifest = IrodoriManifest(
  generation: IrodoriServerModelVersion.v5,
  environmentSubdir: 'v5',
  pythonVersion: '3.12',
  pythonRelease: '3.12.14',
  server: IrodoriSourceArchive(
    repo: 'Aratako/Irodori-TTS-Server',
    commit: '28e96954b99f00815287d2aefad7e7b4fe9e0687',
    dirName: 'server',
    size: 296988,
    sha256: '475f8f8652788ca861d1f18352490e280ee317ce3361f4744b19a50ff952f32c',
  ),
  dependencies: <IrodoriSourceArchive>[
    IrodoriSourceArchive(
      repo: 'Aratako/Irodori-TTS',
      commit: '8761685dfca6fa5fd56a4f1db0316f8254a4ee6a',
      dirName: 'irodori-tts',
      size: 685870,
      sha256:
          '7f5396ae563581665f031985030f8d8f51966a42bb8e95fcecb33aaa7fdb4d01',
      lockedRequirement:
          'irodori-tts @ git+https://github.com/Aratako/Irodori-TTS.git'
          '@8761685dfca6fa5fd56a4f1db0316f8254a4ee6a',
    ),
    _kDacvaeSource,
    _kSilentcipherSource,
  ],
  models: <IrodoriModelChoice, IrodoriModelRepo>{
    // tokenizer 两个文件不是 LFS 文件，摘要是按同一 revision 下载后算的。
    IrodoriModelChoice.v5Small: IrodoriModelRepo(
      repo: 'Aratako/Irodori-TTS-v5-Small',
      revision: '3cb234a8a617ae9acfbb96daf86580800ba4e482',
      files: <IrodoriPinnedFile>[
        IrodoriPinnedFile(
          path: 'model.safetensors',
          size: 4747968826,
          sha256:
              '2f586748437a555f8d319b4c9b80c17563a50542715a6565ac351022c35ba718',
        ),
        IrodoriPinnedFile(
          path: 'tokenizer/tokenizer.json',
          size: 6721090,
          sha256:
              '49db3a9c8fd42d33e573900414a3533867ba50119853cea8efeca9c451b2d785',
        ),
        IrodoriPinnedFile(
          path: 'tokenizer/tokenizer_config.json',
          size: 928,
          sha256:
              'f099107fde98d0c2d77a759f0f0212ae941ae2c55251be1f95147e0d0a9dc877',
        ),
      ],
    ),
  },
  // v5 服务端的 `codec_repo` 默认仍是这个仓库，库里按本地路径加载、不钉 revision；
  // HF 上它的 main 仍是 47376ee：两代共用同一份文件。
  codec: _kCodec,
);

/// irodori-tts 带的两个 git 依赖（两代的 `uv.lock` 钉的是同一 commit）。
const IrodoriSourceArchive _kDacvaeSource = IrodoriSourceArchive(
  repo: 'facebookresearch/dacvae',
  commit: '414c20785fc3a28373073ea8ef7a1316eeeaca6e',
  dirName: 'dacvae',
  size: 31258,
  sha256: 'f8ca32de462acc6405d2b07e07f284c56ebddb79e2501b1bb3dd408ac34072b3',
  lockedRequirement:
      'dacvae @ git+https://github.com/facebookresearch/dacvae'
      '@414c20785fc3a28373073ea8ef7a1316eeeaca6e',
);
const IrodoriSourceArchive _kSilentcipherSource = IrodoriSourceArchive(
  repo: 'SesameAILabs/silentcipher',
  commit: 'd46d7d0893a583d8968ab3a6626e2289faec9152',
  dirName: 'silentcipher',
  size: 6074692,
  sha256: 'c9e47951a01cd05c8cbf1c5bd9e0b5e7990f0f7bd7ebcf6c39c00aa18bc2f18c',
  lockedRequirement:
      'silentcipher @ git+https://github.com/SesameAILabs/silentcipher.git'
      '@d46d7d0893a583d8968ab3a6626e2289faec9152',
);

/// 两代共用的编解码器（模型目录共用，同一份文件只下一次）。
const IrodoriModelRepo _kCodec = IrodoriModelRepo(
  repo: 'Aratako/Semantic-DACVAE-Japanese-32dim',
  revision: '47376ee24834d7a05a48ebabfe3cde29b3c5e214',
  files: <IrodoriPinnedFile>[
    IrodoriPinnedFile(
      path: 'weights.pth',
      size: 429620065,
      sha256:
          'db120339c5ee7eca1912cdf29bc612b947a0808e69c3cebfb4936b45a762c1d5',
    ),
  ],
);

const IrodoriPinnedFile _kTokenizerJson = IrodoriPinnedFile(
  path: 'tokenizer/tokenizer.json',
  size: 6718495,
  sha256: '6a0734cf21c802169defaffe719bc2ef12bb9d0be37e54b61ed27aa89394723d',
);
const IrodoriPinnedFile _kTokenizerConfig = IrodoriPinnedFile(
  path: 'tokenizer/tokenizer_config.json',
  size: 668,
  sha256: 'd229a271c64de1a7939d20d3665498e873fa91d5ee2edf135d73ec752cb9c9d3',
);

/// 本机平台对应的 uv 发行包键（[IrodoriUvRelease.assets]）；不支持返回 null。
/// macOS 只出 Apple Silicon（torch 2.10 也没有 Intel Mac 的轮子）。
String? irodoriPlatformKey([Abi? abi]) => switch (abi ?? Abi.current()) {
  Abi.windowsX64 => 'windows_x64',
  Abi.macosArm64 => 'macos_arm64',
  Abi.linuxX64 => 'linux_x64',
  Abi.linuxArm64 => 'linux_arm64',
  _ => null,
};

/// 后端的默认值：N 卡 → cu128；其余 → cpu（macOS 的 cpu extra 走 PyPI torch，
/// 服务按 `IRODORI_MODEL_DEVICE=auto` 自己用上 MPS）。ROCm 只能手选（只有 Linux）。
IrodoriTorchBackend irodoriBackendFor({
  required String? nvidiaGpu,
  required bool isMacOS,
}) => !isMacOS && nvidiaGpu != null
    ? IrodoriTorchBackend.cu128
    : IrodoriTorchBackend.cpu;

/// 本平台可选的后端（官方：cu128 只有 Linux / Windows 轮子，rocm 只有 Linux）。
List<IrodoriTorchBackend> irodoriBackendsFor({
  required bool isMacOS,
  required bool isLinux,
}) => <IrodoriTorchBackend>[
  if (!isMacOS) IrodoriTorchBackend.cu128,
  if (isLinux) IrodoriTorchBackend.rocm,
  IrodoriTorchBackend.cpu,
];

/// 后端在 PyTorch 官方源里的索引（`pyproject.toml` 的 `[[tool.uv.index]]`）。
String irodoriTorchIndexUrl(IrodoriTorchBackend backend) => switch (backend) {
  IrodoriTorchBackend.cu128 => 'https://download.pytorch.org/whl/cu128',
  IrodoriTorchBackend.rocm => 'https://download.pytorch.org/whl/rocm7.1',
  IrodoriTorchBackend.cpu => 'https://download.pytorch.org/whl/cpu',
};

/// 安装目录下 app 专属的子目录：一切（uv、Python、缓存、环境、模型、声音）都在这里，
/// 「删除」也只删它——用户选的安装目录本身绝不碰。
const String kIrodoriInstallSubdir = 'fushi-irodori-tts';

String irodoriPackageDir(String installDir) =>
    p.join(installDir, kIrodoriInstallSubdir);

/// 一份安装里某一代环境的目录布局（[root] = 专属子目录）。
///
/// uv、受管 Python、uv 缓存、模型、上传的声音、HF 缓存在 [root] 下两代共用；源码、
/// 锁定清单、`.venv`、下载暂存区与状态文件在本代的 [environmentDir] 下，两代互不覆盖。
class IrodoriInstallLayout {
  const IrodoriInstallLayout(
    this.root, {
    required this.environment,
    this.windows,
  });

  final String root;

  /// 这份布局对应的那一代环境（[IrodoriManifest.environmentSubdir]）。
  final IrodoriManifest environment;

  /// 测试可强制按某个平台排布；null = 本机。
  final bool? windows;

  bool get _win => windows ?? Platform.isWindows;

  /// 同一份安装里另一代环境的布局。
  IrodoriInstallLayout withEnvironment(IrodoriManifest other) =>
      IrodoriInstallLayout(root, environment: other, windows: windows);

  // ── 两代共用 ──
  String get uvDir => p.join(root, 'uv');
  String get uvExecutable => p.join(uvDir, _win ? 'uv.exe' : 'uv');
  String get uvVersionMarker => p.join(uvDir, '.fushi_version');
  String get pythonDir => p.join(root, 'python');
  String get cacheDir => p.join(root, 'cache');
  String get modelsDir => p.join(root, 'models');
  String modelDir(IrodoriModelRepo repo) => p.join(modelsDir, repo.dirName);
  String modelFile(IrodoriModelRepo repo, IrodoriPinnedFile file) =>
      p.join(modelDir(repo), p.joinAll(file.path.split('/')));
  String get voicesDir => p.join(root, 'voices');
  String get hfHome => p.join(root, 'hf');

  // ── 本代专属 ──
  String get environmentDir => environment.environmentSubdir.isEmpty
      ? root
      : p.join(root, environment.environmentSubdir);
  String get srcDir => p.join(environmentDir, 'src');
  String sourceDir(IrodoriSourceArchive archive) =>
      p.join(srcDir, archive.dirName);
  String get serverDir => p.join(srcDir, 'server');
  String get venvDir => p.join(serverDir, '.venv');
  String get venvPython => _win
      ? p.join(venvDir, 'Scripts', 'python.exe')
      : p.join(venvDir, 'bin', 'python');
  String get exportedRequirements =>
      p.join(environmentDir, 'requirements.lock.txt');
  String get requirements => p.join(environmentDir, 'requirements.txt');

  /// 下载暂存区（源码 zip 两代同名，所以按代分开）。
  String get downloadsDir => p.join(environmentDir, 'downloads');
  String get stateFile => p.join(environmentDir, 'fushi_irodori_state.json');

  /// 已装好的环境（[IrodoriInstallState]）；没有 / 坏了返回 null。
  IrodoriInstallState? readState() {
    try {
      final File file = File(stateFile);
      if (!file.existsSync()) return null;
      return IrodoriInstallState.fromJson(jsonDecode(file.readAsStringSync()));
    } on Object {
      return null;
    }
  }

  void writeState(IrodoriInstallState state) {
    File(stateFile).writeAsStringSync(jsonEncode(state.toJson()));
  }

  /// [repo] 的文件是不是都在（下载器只在校验通过后才落成正式文件，所以体积对就是
  /// 校验过的那份）。
  bool hasModel(IrodoriModelRepo repo) {
    for (final IrodoriPinnedFile f in repo.files) {
      final File file = File(modelFile(repo, f));
      if (!file.existsSync() || file.lengthSync() != f.size) return false;
    }
    return true;
  }

  String get _venvConfig => p.join(venvDir, 'pyvenv.cfg');

  /// 本代 Python 环境能不能用；能用返回 null。引擎（就绪 / 按需拉起）与安装器（要不要
  /// 重建环境）共用这一个判据，免得「状态说装好了、服务却起不来」。[backend] 非 null 时
  /// 还要求装的是这个后端（安装器换后端要重建）。
  IrodoriEnvironmentIssue? environmentIssue(
    IrodoriCatalog catalog, {
    IrodoriTorchBackend? backend,
  }) {
    final IrodoriInstallState? state = readState();
    if (state == null || !File(venvPython).existsSync()) {
      return IrodoriEnvironmentIssue.missing;
    }
    if (state.environmentRevision != catalog.environmentRevision(environment) ||
        (backend != null && state.backend != backend)) {
      return IrodoriEnvironmentIssue.outdated;
    }
    final String? home = readVenvHome();
    if (home == null) return IrodoriEnvironmentIssue.missing;
    // 旧版装的环境都经 uv 的次版本 junction 找解释器。正常启动的 app 走得通、服务照常
    // 起得来，不要求重建；只有本进程真的走不通（开了 RedirectionGuard，子进程同样继承；
    // 或链接悬空）才算坏。
    if (_win && irodoriPathCrossesLink(root, home)) {
      return irodoriInterpreterReachable(home)
          ? null
          : IrodoriEnvironmentIssue.linkedInterpreter;
    }
    if (!Directory(home).existsSync()) return IrodoriEnvironmentIssue.missing;
    return null;
  }

  /// `.venv/pyvenv.cfg` 里的 `home`（基础解释器所在目录）；没有 / 读不了返回 null。
  String? readVenvHome() {
    try {
      final File file = File(_venvConfig);
      if (!file.existsSync()) return null;
      for (final String line in const LineSplitter().convert(
        file.readAsStringSync(),
      )) {
        final int eq = line.indexOf('=');
        if (eq < 0 || line.substring(0, eq).trim() != 'home') continue;
        final String value = line.substring(eq + 1).trim();
        return value.isEmpty ? null : value;
      }
    } on FileSystemException {
      return null;
    }
    return null;
  }
}

/// 一代 Python 环境为什么不能用（[IrodoriInstallLayout.environmentIssue]）。持久化
/// 不存；CLI `models status` 里的 `environmentIssue` 是 [name]。
enum IrodoriEnvironmentIssue {
  /// 没装 / 没装完 / 被删了（状态文件、`.venv` 解释器、`pyvenv.cfg` 或它指的基础解释器
  /// 缺一样）。
  missing,

  /// 装的时候的环境清单与现在的不一致（app 升级换了 uv / 源码 commit），或安装器要换
  /// 后端：要重建。
  outdated,

  /// Windows：`.venv` 经目录链接（uv 建的次版本 junction）找基础解释器，而本进程走不通
  /// 这条链接（开了 RedirectionGuard，或链接悬空），服务起不来（BUG-6366），要按补丁
  /// 版本重建。走得通的同一份环境照常可用，不报这一项。
  linkedInterpreter,
}

/// 本进程此刻能不能打开 [home]（`pyvenv.cfg` 的 `home`）里的 Windows 基础解释器。
///
/// 直接做服务进程要做的那件事——穿过路径上的链接打开解释器：开了 RedirectionGuard 的
/// 进程在这一步报 448，链接悬空则找不到文件。子进程继承同一项缓解，所以本进程的结论就是
/// 服务进程的结论。
bool irodoriInterpreterReachable(String home) {
  try {
    File(p.join(home, 'python.exe')).openSync().closeSync();
    return true;
  } on FileSystemException {
    return false;
  }
}

/// [path] 从 [root] 往下的那几级里有没有目录链接（Windows 的 junction / 符号链接，
/// `FileSystemEntity.isLinkSync` 两种都认；只看本身、不解析，开了 RedirectionGuard
/// 的进程里也读得到）。[root] 以上不看（用户自己的目录结构，不归安装管）；[path] 不在
/// [root] 下时一路看到盘根。纯文件系统判断，测试直接调。
bool irodoriPathCrossesLink(String root, String path) {
  final String top = p.normalize(p.absolute(root));
  String current = p.normalize(p.absolute(path));
  // p.equals：Windows 上大小写不敏感（pyvenv.cfg 里的大小写未必与设置里的一致）。
  while (!p.equals(current, top) && p.dirname(current) != current) {
    if (FileSystemEntity.isLinkSync(current)) return true;
    current = p.dirname(current);
  }
  return false;
}

/// 专属目录里记下的「装到哪一步了」。
class IrodoriInstallState {
  const IrodoriInstallState({
    required this.environmentRevision,
    required this.backend,
  });

  /// 装环境时的 [IrodoriCatalog.environmentRevision]。
  final String environmentRevision;
  final IrodoriTorchBackend backend;

  Map<String, Object?> toJson() => <String, Object?>{
    'environmentRevision': environmentRevision,
    'backend': backend.name,
  };

  static IrodoriInstallState? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? revision = raw['environmentRevision'];
    final IrodoriTorchBackend? backend = IrodoriTorchBackend.values
        .where((IrodoriTorchBackend b) => b.name == raw['backend'])
        .firstOrNull;
    if (revision is! String || backend == null) return null;
    return IrodoriInstallState(environmentRevision: revision, backend: backend);
  }
}

/// 把 `uv export --frozen` 的锁定清单改成不需要 git 的版本（纯函数，测试直接调）：
/// - [localSources] 里每一行 git 依赖（原样一行 → 本地目录）换成 `name @ file:///…`；
///   少一行或多出别的 git 依赖都抛 [FormatException]（锁文件与清单对不上，宁可不装）；
/// - `--extra-index-url` 只留所选后端那一个 PyTorch 源（macOS 一个都不留：cpu extra
///   在 macOS 用 PyPI 的 torch）；
/// - 末尾加上服务本体（[serverDir]，`--no-emit-project` 导出时没带它）。
String rewriteIrodoriRequirements(
  String exported, {
  required Map<String, String> localSources,
  required IrodoriTorchBackend backend,
  required bool isMacOS,
  required String serverDir,
  required bool windowsPaths,
}) {
  String fileUri(String dir) => Uri.file(dir, windows: windowsPaths).toString();
  final String keepIndex = irodoriTorchIndexUrl(backend);
  final Set<String> replaced = <String>{};
  final List<String> out = <String>[];
  for (final String line in const LineSplitter().convert(exported)) {
    final String trimmed = line.trim();
    if (trimmed.startsWith('--extra-index-url')) {
      final String url = trimmed.substring('--extra-index-url'.length).trim();
      if (!isMacOS && url == keepIndex) out.add(line);
      continue;
    }
    String? rewritten;
    for (final MapEntry<String, String> e in localSources.entries) {
      if (trimmed == e.key || trimmed.startsWith('${e.key} ')) {
        final String name = e.key.split(' @ ').first.trim();
        rewritten =
            '$name @ ${fileUri(e.value)}${trimmed.substring(e.key.length)}';
        replaced.add(e.key);
        break;
      }
    }
    if (rewritten != null) {
      out.add(rewritten);
      continue;
    }
    if (!trimmed.startsWith('#') && trimmed.contains('git+')) {
      throw FormatException('unexpected git requirement: $trimmed');
    }
    out.add(line);
  }
  final Set<String> missing = localSources.keys.toSet().difference(replaced);
  if (missing.isNotEmpty) {
    throw FormatException('locked git requirement not found: $missing');
  }
  out.add('irodori-tts-server @ ${fileUri(serverDir)}');
  return '${out.join('\n')}\n';
}

/// 安装进行到哪一步。
enum IrodoriInstallStep {
  idle,
  downloadingUv,
  downloadingSource,
  installingPython,
  installingPackages,
  downloadingModel,
  done,
  failed,
  cancelled,
}

/// 安装失败的原因（UI 翻译成文案；细节在 [IrodoriInstaller.detail] 与安装日志）。
enum IrodoriInstallFailure {
  /// 本平台没有可用的 uv / PyTorch 组合。
  unsupported,

  /// 下载连不上。
  network,

  /// 下完体积 / sha256 对不上（已删掉坏文件，重试会从头下）。
  corrupt,

  /// 写不进安装目录（权限、磁盘满）。
  disk,

  /// uv / Python 环境那几步失败（看安装日志）。
  environment,
}

/// 起一个安装命令（测试注入假进程）。不继承父进程里 `UV_*` / `VIRTUAL_ENV` 之类会
/// 改变 uv 行为的环境变量：[environment] 是完整环境。
typedef IrodoriCommandSpawn =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      required String workingDirectory,
      required Map<String, String> environment,
    });

Future<Process> _registrySpawn(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
  required Map<String, String> environment,
}) => HelperProcessRegistry.instance.start(
  executable,
  arguments,
  workingDirectory: workingDirectory,
  environment: environment,
  includeParentEnvironment: false,
);

/// 父进程环境里会改变 uv / Python 行为的变量（不传给安装命令与服务）。
bool irodoriInheritedEnvBlocked(String key) {
  final String k = key.toUpperCase();
  return k.startsWith('UV_') ||
      k == 'VIRTUAL_ENV' ||
      k.startsWith('CONDA') ||
      k == 'PYTHONPATH' ||
      k == 'PYTHONHOME' ||
      k == 'PYTHONSTARTUP' ||
      k == 'PIP_INDEX_URL' ||
      k == 'PIP_EXTRA_INDEX_URL';
}

/// 下载 uv → 取源码 → 装 Python 与依赖 → 下模型。进度经 [EngineChangeNotifier] 通知。
/// 装的是所选模型那一代的环境（[IrodoriCatalog.manifestFor]），另一代的环境不碰。
/// 每一步都可重入：已完成的（uv 版本对、源码 commit 对、环境指纹与后端对、模型文件
/// 齐）直接跳过，所以「换模型」「装到一半取消后重装」都只补缺的那部分。
class IrodoriInstaller extends EngineChangeNotifier {
  IrodoriInstaller({
    required HttpClient Function() httpClientFactory,
    this.catalog = kIrodoriCatalog,
    ResumableDownloadOpen? open,
    IrodoriCommandSpawn? spawn,
    Future<Map<String, String>> Function()? childProxyEnvironment,
    String? platformKey,
    bool? isMacOS,
    bool? windowsPaths,
  }) : _httpClientFactory = httpClientFactory,
       _openOverride = open,
       _spawn = spawn ?? _registrySpawn,
       _childProxyEnvironment = childProxyEnvironment,
       _platformKey = platformKey ?? irodoriPlatformKey(),
       _isMacOS = isMacOS ?? Platform.isMacOS,
       _windowsPaths = windowsPaths ?? Platform.isWindows;

  final IrodoriCatalog catalog;
  final HttpClient Function() _httpClientFactory;
  final ResumableDownloadOpen? _openOverride;
  final IrodoriCommandSpawn _spawn;
  final Future<Map<String, String>> Function()? _childProxyEnvironment;
  final String? _platformKey;
  final bool _isMacOS;
  final bool _windowsPaths;

  IrodoriInstallStep step = IrodoriInstallStep.idle;
  IrodoriInstallFailure? failure;

  /// 当前在下的东西（文件名 / 仓库名），UI 显示用。
  String? currentItem;
  int receivedBytes = 0;
  int? totalBytes;

  /// 失败时的技术细节（进日志，不直接给用户看）。
  String? detail;

  /// 安装命令的输出尾（UI「安装日志」）。
  static const int logTailLines = 300;
  final List<String> _log = <String>[];
  List<String> get logTail => List<String>.unmodifiable(_log);

  bool get isBusy =>
      _inFlight.active ||
      switch (step) {
        IrodoriInstallStep.downloadingUv ||
        IrodoriInstallStep.downloadingSource ||
        IrodoriInstallStep.installingPython ||
        IrodoriInstallStep.installingPackages ||
        IrodoriInstallStep.downloadingModel => true,
        _ => false,
      };

  /// 在途安装登记：同步占位防并发重入，完成信号给「删除」等。
  final LocalInstallRun _inFlight = LocalInstallRun();
  final ModelWriteRevision commandVersion = ModelWriteRevision();

  bool _cancelled = false;
  HttpClient? _client;
  Process? _process;

  void _set(IrodoriInstallStep next, [IrodoriInstallFailure? why]) {
    step = next;
    failure = why;
    notifyListeners();
  }

  void _appendLog(String line) {
    _log.add(line);
    if (_log.length > logTailLines) {
      _log.removeRange(0, _log.length - logTailLines);
    }
  }

  /// 取消进行中的安装。撤销正占用时排在它之后执行（不吞掉用户的取消）。
  Future<void> cancel() {
    if (!isBusy) return Future<void>.value();
    return commandVersion.advanceThen(() {
      if (!isBusy) return;
      _cancelled = true;
      _client?.close(force: true);
      _process?.kill();
    });
  }

  /// 取消并等安装函数真正返回（下载 client / 子进程 / 文件句柄都已收尾）。
  /// 「删除」必须先等它，再动安装目录。
  Future<void> cancelAndWait() async {
    await cancel();
    await _inFlight.idle;
  }

  /// 装进 [root]（专属子目录，见 [irodoriPackageDir]）。成功返回 true；失败 / 取消
  /// 返回 false（原因在 [failure]）。
  Future<bool> install({
    required String root,
    required IrodoriTorchBackend backend,
    required IrodoriModelChoice model,
    required IrodoriDownloadSource source,
  }) async {
    if (commandVersion.busy || !_inFlight.tryBegin()) return false;
    try {
      return await _install(
        root: root,
        backend: backend,
        model: model,
        source: source,
      );
    } finally {
      _inFlight.end();
      notifyListeners();
    }
  }

  Future<bool> _install({
    required String root,
    required IrodoriTorchBackend backend,
    required IrodoriModelChoice model,
    required IrodoriDownloadSource source,
  }) async {
    _cancelled = false;
    receivedBytes = 0;
    totalBytes = null;
    currentItem = null;
    detail = null;
    _log.clear();
    final IrodoriUvAsset? uvAsset = _platformKey == null
        ? null
        : catalog.uv.assets[_platformKey];
    final IrodoriManifest? manifest = catalog.manifestFor(model);
    final IrodoriModelRepo? modelRepo = manifest?.models[model];
    if (uvAsset == null || manifest == null || modelRepo == null) {
      detail = 'platform $_platformKey, model ${model.name}';
      _set(IrodoriInstallStep.failed, IrodoriInstallFailure.unsupported);
      return false;
    }
    final IrodoriInstallLayout layout = IrodoriInstallLayout(
      root,
      environment: manifest,
      windows: _windowsPaths,
    );
    final HttpClient client = _httpClientFactory();
    _client = client;
    try {
      try {
        for (final String dir in <String>[
          layout.root,
          layout.downloadsDir,
          layout.srcDir,
          layout.voicesDir,
          layout.modelsDir,
        ]) {
          await Directory(dir).create(recursive: true);
        }
      } on FileSystemException catch (e) {
        return _fail(IrodoriInstallFailure.disk, e.message);
      }

      // ① uv（单文件可执行，钉版本 + sha256）。
      if (!_uvReady(layout)) {
        _set(IrodoriInstallStep.downloadingUv);
        final File? archive = await _download(
          client,
          url: catalog.uv.url(uvAsset),
          destination: File(p.join(layout.downloadsDir, uvAsset.name)),
          size: uvAsset.size,
          sha256: uvAsset.sha256,
          label: 'uv ${catalog.uv.version}',
        );
        if (archive == null) return false;
        if (!await _installUv(layout, archive, uvAsset)) return false;
      }
      if (_cancelled) return _cancel();

      // ② 源码（服务本体 + 三个 git 依赖，按清单的 commit）。
      final bool environmentReady =
          layout.environmentIssue(catalog, backend: backend) == null;
      if (!environmentReady) {
        for (final IrodoriSourceArchive archive in <IrodoriSourceArchive>[
          manifest.server,
          ...manifest.dependencies,
        ]) {
          if (_sourceReady(layout, archive)) continue;
          _set(IrodoriInstallStep.downloadingSource);
          final File? zip = await _download(
            client,
            url: archive.url,
            destination: File(
              p.join(layout.downloadsDir, '${archive.dirName}.zip'),
            ),
            size: archive.size,
            sha256: archive.sha256,
            label: archive.repo,
          );
          if (zip == null) return false;
          if (!await _extractSource(layout, archive, zip)) return false;
          if (_cancelled) return _cancel();
        }

        // ③ 受管 Python + 锁定依赖。
        if (!await _installEnvironment(layout, manifest, backend)) return false;
        try {
          layout.writeState(
            IrodoriInstallState(
              environmentRevision: catalog.environmentRevision(manifest),
              backend: backend,
            ),
          );
        } on FileSystemException catch (e) {
          return _fail(IrodoriInstallFailure.disk, e.message);
        }
      }
      if (_cancelled) return _cancel();

      // ④ 模型（可续传、sha256 校验；服务启动时以本地路径加载）。
      for (final IrodoriModelRepo repo in <IrodoriModelRepo>[
        modelRepo,
        manifest.codec,
      ]) {
        if (!await _downloadModel(client, layout, repo, source)) return false;
      }
      currentItem = null;
      // 下载暂存区只放 uv / 源码 zip，装完就没用了。
      try {
        await Directory(layout.downloadsDir).delete(recursive: true);
      } on FileSystemException {
        // 删不掉不影响使用。
      }
      _set(IrodoriInstallStep.done);
      return true;
    } finally {
      _client = null;
      client.close(force: true);
    }
  }

  bool _fail(IrodoriInstallFailure why, String? message) {
    if (_cancelled) return _cancel();
    detail = message;
    if (message != null) _appendLog('[failed] $message');
    _set(IrodoriInstallStep.failed, why);
    return false;
  }

  bool _cancel() {
    _set(IrodoriInstallStep.cancelled);
    return false;
  }

  bool _uvReady(IrodoriInstallLayout layout) {
    try {
      return File(layout.uvExecutable).existsSync() &&
          File(layout.uvVersionMarker).readAsStringSync().trim() ==
              catalog.uv.version;
    } on FileSystemException {
      return false;
    }
  }

  static String _sourceMarker(String dir) => p.join(dir, '.fushi_commit');

  bool _sourceReady(IrodoriInstallLayout layout, IrodoriSourceArchive a) {
    try {
      return File(
            _sourceMarker(layout.sourceDir(a)),
          ).readAsStringSync().trim() ==
          a.commit;
    } on FileSystemException {
      return false;
    }
  }

  Future<ResumableDownloadResponse> _open(
    HttpClient client,
    Uri uri,
    Map<String, String> headers,
  ) {
    final ResumableDownloadOpen? override = _openOverride;
    if (override != null) return override(uri, headers);
    return openLocalServiceGet(client, uri, headers);
  }

  /// 下一个钉死摘要的文件；失败已置好 [failure] 并返回 null。
  Future<File?> _download(
    HttpClient client, {
    required Uri url,
    required File destination,
    required int size,
    required String sha256,
    required String label,
    int baseReceived = 0,
    int? overallTotal,
  }) async {
    currentItem = label;
    receivedBytes = baseReceived;
    totalBytes = overallTotal ?? size;
    notifyListeners();
    if (await destination.exists() && await destination.length() == size) {
      receivedBytes = baseReceived + size;
      return destination;
    }
    try {
      await destination.parent.create(recursive: true);
      return await ResumableDownloader(
        url: url.toString(),
        destination: destination,
        partFile: File('${destination.path}.part'),
        open: (Uri uri, Map<String, String> headers) =>
            _open(client, uri, headers),
        expectedSize: size,
        expectedSha256: sha256,
        firstByteTimeout: const Duration(seconds: 60),
        bodyTimeout: const Duration(seconds: 60),
        onProgress: (int received, int? _) {
          receivedBytes = baseReceived + received;
          notifyListeners();
        },
      ).download();
    } on ResumableDownloadIntegrityException catch (e) {
      _fail(IrodoriInstallFailure.corrupt, '$label: ${e.message}');
      return null;
    } on FileSystemException catch (e) {
      _fail(IrodoriInstallFailure.disk, '$label: ${e.message}');
      return null;
    } on Object catch (e) {
      _fail(
        IrodoriInstallFailure.network,
        '$label: ${describeDownloadFailure(e)}',
      );
      return null;
    }
  }

  Future<bool> _installUv(
    IrodoriInstallLayout layout,
    File archive,
    IrodoriUvAsset asset,
  ) async {
    try {
      final String wanted = _windowsPaths ? 'uv.exe' : 'uv';
      final bool found = await _extractUvInIsolate(
        archivePath: archive.path,
        isZip: asset.isZip,
        wanted: wanted,
        destPath: layout.uvExecutable,
      );
      if (!found) {
        return _fail(IrodoriInstallFailure.corrupt, 'no $wanted in archive');
      }
      if (!_windowsPaths) {
        final ProcessResult r = await Process.run('chmod', <String>[
          '755',
          layout.uvExecutable,
        ]);
        if (r.exitCode != 0) {
          return _fail(IrodoriInstallFailure.disk, 'chmod: ${r.stderr}');
        }
      }
      await File(layout.uvVersionMarker).writeAsString(catalog.uv.version);
      await archive.delete();
      return true;
    } on FileSystemException catch (e) {
      return _fail(IrodoriInstallFailure.disk, e.message);
    } on Exception catch (e) {
      return _fail(IrodoriInstallFailure.corrupt, 'uv archive: $e');
    }
  }

  /// 解一个 GitHub 源码 zip 到 `src/<dirName>`：去掉 GitHub 加的那层顶层目录，拒绝
  /// 越出目标目录的条目。
  Future<bool> _extractSource(
    IrodoriInstallLayout layout,
    IrodoriSourceArchive archive,
    File zip,
  ) async {
    final String target = layout.sourceDir(archive);
    try {
      final Directory dir = Directory(target);
      if (await dir.exists()) await dir.delete(recursive: true);
      await dir.create(recursive: true);
      final String? badEntry = await _extractSourceInIsolate(
        zipPath: zip.path,
        target: target,
      );
      if (badEntry != null) {
        return _fail(IrodoriInstallFailure.corrupt, 'bad entry $badEntry');
      }
      await File(_sourceMarker(target)).writeAsString(archive.commit);
      await zip.delete();
      return true;
    } on FileSystemException catch (e) {
      return _fail(IrodoriInstallFailure.disk, e.message);
    } on Exception catch (e) {
      return _fail(IrodoriInstallFailure.corrupt, '${archive.repo}: $e');
    }
  }

  /// uv 命令的环境：缓存 / 受管 Python 都钉在专属目录；父进程里会改变 uv 行为的
  /// 变量不带；app 设了代理时经本机中继出网。
  Future<Map<String, String>> _uvEnvironment(
    IrodoriInstallLayout layout,
  ) async {
    Map<String, String> proxy = const <String, String>{};
    final Future<Map<String, String>> Function()? proxyEnv =
        _childProxyEnvironment;
    if (proxyEnv != null) {
      try {
        proxy = await proxyEnv();
      } on Object catch (e) {
        _appendLog('[proxy relay unavailable: $e]');
      }
    }
    return <String, String>{
      for (final MapEntry<String, String> e in Platform.environment.entries)
        if (!irodoriInheritedEnvBlocked(e.key)) e.key: e.value,
      ...proxy,
      'UV_CACHE_DIR': layout.cacheDir,
      'UV_PYTHON_INSTALL_DIR': layout.pythonDir,
      'UV_PYTHON_BIN_DIR': p.join(layout.pythonDir, 'bin'),
      'UV_NO_PROGRESS': '1',
      'PYTHONUTF8': '1',
      'PYTHONIOENCODING': 'utf-8',
    };
  }

  Future<bool> _installEnvironment(
    IrodoriInstallLayout layout,
    IrodoriManifest manifest,
    IrodoriTorchBackend backend,
  ) async {
    final Map<String, String> env = await _uvEnvironment(layout);
    final String uv = layout.uvExecutable;
    currentItem = null;
    receivedBytes = 0;
    totalBytes = null;

    _set(IrodoriInstallStep.installingPython);
    if (!await _runStep(
      uv,
      <String>[
        'python',
        'install',
        manifest.pythonRelease,
        '--no-bin',
        '--no-registry',
        '--no-config',
      ],
      workingDirectory: layout.root,
      environment: env,
    )) {
      return false;
    }
    if (_cancelled) return _cancel();

    _set(IrodoriInstallStep.installingPackages);
    // 导出官方锁文件里该 extra 的依赖（--frozen：只读 uv.lock，不重新解析、不碰 git）。
    if (!await _runStep(
      uv,
      <String>[
        'export',
        '--frozen',
        '--extra',
        backend.name,
        '--no-emit-project',
        '--emit-index-url',
        '--format',
        'requirements-txt',
        '--output-file',
        layout.exportedRequirements,
      ],
      workingDirectory: layout.serverDir,
      environment: env,
    )) {
      return false;
    }
    try {
      final String rewritten = rewriteIrodoriRequirements(
        await File(layout.exportedRequirements).readAsString(),
        localSources: <String, String>{
          for (final IrodoriSourceArchive d in manifest.dependencies)
            if (d.lockedRequirement != null)
              d.lockedRequirement!: layout.sourceDir(d),
        },
        backend: backend,
        isMacOS: _isMacOS,
        serverDir: layout.serverDir,
        windowsPaths: _windowsPaths,
      );
      await File(layout.requirements).writeAsString(rewritten);
    } on FormatException catch (e) {
      return _fail(IrodoriInstallFailure.environment, e.message);
    } on FileSystemException catch (e) {
      return _fail(IrodoriInstallFailure.disk, e.message);
    }
    if (_cancelled) return _cancel();
    if (!await _runStep(
      uv,
      <String>[
        'venv',
        layout.venvDir,
        // 要补丁版本：`.venv` 直接指补丁目录，不经 uv 的次版本链接（见
        // [IrodoriManifest.pythonRelease]）。
        '--python',
        manifest.pythonRelease,
        '--managed-python',
        '--no-python-downloads',
        '--clear',
        '--no-config',
      ],
      workingDirectory: layout.serverDir,
      environment: env,
    )) {
      return false;
    }
    if (_cancelled) return _cancel();
    // 每个包都带锁文件里的 sha256，多个索引里不论从哪取都必须是那个文件。
    return _runStep(
      uv,
      <String>[
        'pip',
        'sync',
        '--python',
        layout.venvPython,
        '--index-strategy',
        'unsafe-best-match',
        '--no-config',
        layout.requirements,
      ],
      workingDirectory: layout.serverDir,
      environment: env,
    );
  }

  /// 跑一条安装命令，输出进安装日志；非零退出 → environment 失败。
  Future<bool> _runStep(
    String executable,
    List<String> arguments, {
    required String workingDirectory,
    required Map<String, String> environment,
  }) async {
    if (_cancelled) return _cancel();
    _appendLog('\$ ${p.basename(executable)} ${arguments.join(' ')}');
    notifyListeners();
    final Process process;
    try {
      process = await _spawn(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
      );
    } on ProcessException catch (e) {
      return _fail(IrodoriInstallFailure.environment, e.message);
    }
    _process = process;
    // 取消落在子进程启动的 await 里时 cancel() 还看不到它：补杀。
    if (_cancelled) process.kill();
    final List<Future<void>> streams = <Future<void>>[
      for (final Stream<List<int>> s in <Stream<List<int>>>[
        process.stdout,
        process.stderr,
      ])
        s
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())
            .listen((String line) {
              if (line.trim().isEmpty) return;
              _appendLog(line);
              notifyListeners();
            })
            .asFuture<void>()
            .catchError((Object _) {}),
    ];
    final int code = await process.exitCode;
    await Future.wait(streams);
    _process = null;
    if (_cancelled) return _cancel();
    if (code != 0) {
      return _fail(
        IrodoriInstallFailure.environment,
        '${p.basename(executable)} ${arguments.first} exited $code',
      );
    }
    return true;
  }

  Future<bool> _downloadModel(
    HttpClient client,
    IrodoriInstallLayout layout,
    IrodoriModelRepo repo,
    IrodoriDownloadSource source,
  ) async {
    if (layout.hasModel(repo)) return true;
    _set(IrodoriInstallStep.downloadingModel);
    int done = 0;
    for (final IrodoriPinnedFile f in repo.files) {
      final File? got = await _download(
        client,
        url: repo.url(source, f),
        destination: File(layout.modelFile(repo, f)),
        size: f.size,
        sha256: f.sha256,
        label: repo.dirName,
        baseReceived: done,
        overallTotal: repo.totalBytes,
      );
      if (got == null) return false;
      if (_cancelled) return _cancel();
      done += f.size;
    }
    return true;
  }
}

/// 从已解压的 POSIX ustar / GNU / PAX TAR 字节流里按 POSIX basename 找到首个普通文件
/// 条目并返回其字节（供 Linux / macOS 的 `uv-*.tar.gz` 发行包用，无需 `package:archive`）。
@visibleForTesting
Uint8List? extractIrodoriTarEntryByBasename(
  Uint8List tar,
  String wantedBasename,
) {
  int offset = 0;
  String? nextLongName;
  while (offset + 512 <= tar.length) {
    bool allZero = true;
    for (int i = 0; i < 512; i++) {
      if (tar[offset + i] != 0) {
        allZero = false;
        break;
      }
    }
    if (allZero) break;

    final int size = _parseTarSize(tar, offset + 124, 12);
    if (size < 0) throw const FormatException('invalid tar entry size');
    final int typeFlag = tar[offset + 156];
    final int dataStart = offset + 512;
    final int dataEnd = dataStart + size;
    if (dataEnd > tar.length) {
      throw const FormatException('truncated tar entry');
    }

    String name = nextLongName ?? _readTarName(tar, offset);
    nextLongName = null;

    if (typeFlag == 0x4C) {
      // GNU LongName ('L')
      nextLongName = _readCString(tar, dataStart, size);
    } else if (typeFlag == 0x78) {
      // PAX extended header ('x')
      final String pax = utf8.decode(
        Uint8List.sublistView(tar, dataStart, dataEnd),
        allowMalformed: true,
      );
      final String? paxPath = _parsePaxPath(pax);
      if (paxPath != null) nextLongName = paxPath;
    } else if (typeFlag == 0 || typeFlag == 0x30) {
      // 普通文件（'\0' 或 '0'）
      if (p.posix.basename(name) == wantedBasename) {
        return Uint8List.fromList(
          Uint8List.sublistView(tar, dataStart, dataEnd),
        );
      }
    }

    final int padded = ((size + 511) ~/ 512) * 512;
    offset = dataStart + padded;
  }
  return null;
}

String _readTarName(Uint8List tar, int headerOffset) {
  final String name = _readCString(tar, headerOffset, 100);
  final String prefix = _readCString(tar, headerOffset + 345, 155);
  return prefix.isEmpty ? name : '$prefix/$name';
}

String _readCString(Uint8List bytes, int start, int maxLen) {
  int end = start;
  final int limit = start + maxLen;
  while (end < limit && bytes[end] != 0) {
    end++;
  }
  return utf8.decode(
    Uint8List.sublistView(bytes, start, end),
    allowMalformed: true,
  );
}

int _parseTarSize(Uint8List bytes, int start, int len) {
  if ((bytes[start] & 0x80) != 0) {
    // GNU base-256（大端，最高位已置 1）
    int value = bytes[start] & 0x7F;
    for (int i = 1; i < len; i++) {
      value = (value << 8) | bytes[start + i];
    }
    return value;
  }
  final String raw = _readCString(bytes, start, len).trim();
  if (raw.isEmpty) return 0;
  return int.tryParse(raw, radix: 8) ?? -1;
}

String? _parsePaxPath(String pax) {
  int pos = 0;
  while (pos < pax.length) {
    final int space = pax.indexOf(' ', pos);
    if (space < 0) break;
    final int? recordLen = int.tryParse(pax.substring(pos, space));
    if (recordLen == null || recordLen <= 0 || pos + recordLen > pax.length) {
      break;
    }
    final String kv = pax.substring(space + 1, pos + recordLen).trimRight();
    if (kv.startsWith('path=')) return kv.substring(5);
    pos += recordLen;
  }
  return null;
}

/// 后台 isolate：从 uv 发行包 [archivePath] 里取出名为 [wanted] 的可执行文件写到 [destPath]；包里
/// 没有返回 false。解压是同步原生调用 / 整包 gzip，不能占住安装器所在的（界面）isolate。
Future<bool> _extractUvInIsolate({
  required String archivePath,
  required bool isZip,
  required String wanted,
  required String destPath,
}) => runIsolateWithRoots(() {
  if (!isZip) {
    final Uint8List? bytes = extractIrodoriTarEntryByBasename(
      Uint8List.fromList(gzip.decode(File(archivePath).readAsBytesSync())),
      wanted,
    );
    if (bytes == null) return false;
    File(destPath)
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes, flush: true);
    return true;
  }
  final FfcZipReader reader = FfcZipReader.openFile(archivePath);
  try {
    final FfcZipEntry? entry = reader.entries
        .where(
          (FfcZipEntry f) => f.isFile && p.posix.basename(f.name) == wanted,
        )
        .firstOrNull;
    if (entry == null) return false;
    Directory(p.dirname(destPath)).createSync(recursive: true);
    reader.extractEntry(entry.index, destPath);
    return true;
  } finally {
    reader.close();
  }
}, debugName: 'irodori-uv-extract');

/// 后台 isolate：把 GitHub 源码包 [zipPath] 解到 [target]（去掉顶层那一层目录）。遇到会越出 [target]
/// 的条目就停下并返回它的名字；全部解完返回 null。
Future<String?> _extractSourceInIsolate({
  required String zipPath,
  required String target,
}) => runIsolateWithRoots(() {
  final FfcZipReader reader = FfcZipReader.openFile(zipPath);
  try {
    for (final FfcZipEntry f in reader.entries) {
      final List<String> parts = f.name
          .split('/')
          .where((String s) => s.isNotEmpty)
          .toList();
      if (parts.length < 2) continue;
      final String out = p.normalize(p.join(target, parts.skip(1).join('/')));
      if (!p.isWithin(target, out)) return f.name;
      if (f.isFile) {
        reader.extractEntry(f.index, out);
      } else if (f.isDirectory) {
        Directory(out).createSync(recursive: true);
      }
    }
    return null;
  } finally {
    reader.close();
  }
}, debugName: 'irodori-source-extract');
