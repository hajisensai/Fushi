/// 音频分析的两个可选模型（opt-in 下载，从不随包）：
///
/// - **Beat This!**（CPJKU，ISMIR 2024，final0 检查点，MIT，https://github.com/CPJKU/beat_this）——拍点 / 强拍；
/// - **htdemucs**（Meta Research Demucs v4，MIT，https://github.com/facebookresearch/demucs）——鼓 / 人声分轨。
///   Meta 的原仓库已归档，原作者在 https://github.com/adefossez/demucs 继续维护；权重仍是 Meta
///   发布的那份（MIT），署名不变。
///
/// 两个 ONNX 文件与 folia-major 早期版本下载的是同一份（folia 的模型清单按 sha256 钉死，
/// `htdemucs.onnx` = sha256 099b5be7…）。托管在本仓预发行 `music-analysis-models-v1`
/// （拍板 pr4211-model-hosting=b，2026-11-23：两个模型代码与权重均 MIT、许可原文随发行附上；
/// 文件与 Hugging Face `HUAI4236/folia-models` 提交 f316d615 逐字节相同，发行说明里有出处），
/// 不再依赖第三方仓库在不在线、改不改名。候选地址 = GitHub 直连 + 用户允许时的 GitHub 加速镜像
/// （[gitHubMirrorCandidates]）；落盘后按 sha256 校验，不符即删、下次重下。
///
/// 移动端只用 Beat This!（htdemucs 在手机 CPU 上一首要数分钟、发热）。
library;

import 'dart:io';
import 'dart:math' show Random;

import 'package:flutter/foundation.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show DownloadableModelFile, ModelDownloadEvent, ModelFileDownloader;
import 'package:fushi_compute/fushi_compute.dart' show ffcSha256File;
import 'package:path/path.dart' as p;

import 'package:fushi/src/utils/net/github_mirrors.dart'
    show gitHubMirrorCandidates;

/// 模型清单版本：换文件时改它（也是模型子目录名），旧目录自然不再被读。
const String kMusicAnalysisModelsVersion = 'v1';

/// 本仓托管这批模型的预发行 tag（随 [kMusicAnalysisModelsVersion] 走：换文件 = 发新 tag）。
const String kMusicAnalysisModelsReleaseTag =
    'music-analysis-models-$kMusicAnalysisModelsVersion';

/// 一个按需下载的模型文件（sha256 钉死）。
@immutable
class MusicAnalysisModelFile implements DownloadableModelFile {
  const MusicAnalysisModelFile({
    required this.fileName,
    required this.expectedBytes,
    required this.sha256,
  });

  @override
  final String fileName;

  @override
  final int expectedBytes;

  /// 小写十六进制。
  final String sha256;

  @override
  String get url =>
      'https://github.com/hajisensai/Fushi/releases/download/'
      '$kMusicAnalysisModelsReleaseTag/$fileName';
}

/// [file] 的下载候选：GitHub 直连在首位，其后是用户允许时的 GitHub 加速镜像。
List<String> musicAnalysisModelUrlCandidates(
  DownloadableModelFile file,
) => <String>[
  for (final Uri u in gitHubMirrorCandidates(Uri.parse(file.url))) u.toString(),
];

/// Beat This! final0（≈83 MB）。
const MusicAnalysisModelFile kMusicBeatThisModel = MusicAnalysisModelFile(
  fileName: 'beat_this.onnx',
  expectedBytes: 83077778,
  sha256: 'c5c1466e08abdb03fdeb50668a06f244b787d564c212490482231a9cfbe9ccbd',
);

/// htdemucs 四轨（≈109 MB）。
const MusicAnalysisModelFile kMusicHtdemucsModel = MusicAnalysisModelFile(
  fileName: 'htdemucs.onnx',
  expectedBytes: 108644650,
  sha256: '099b5be76c1f6922124d07f850250f39d1f33f254a0b8cc90f4ec0dfd0912329',
);

/// 本平台要的模型（移动端不要分轨模型）。
List<MusicAnalysisModelFile> musicAnalysisModelsFor({required bool desktop}) =>
    <MusicAnalysisModelFile>[
      kMusicBeatThisModel,
      if (desktop) kMusicHtdemucsModel,
    ];

/// 本平台是不是桌面（决定要不要分轨模型）。
bool get musicAnalysisIsDesktop =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// 模型目录里一个文件已就绪（存在且长度对）。sha256 在下载完成时校验过一次，之后只看长度。
bool musicAnalysisModelReady(Directory dir, MusicAnalysisModelFile file) {
  final File f = File(p.join(dir.path, file.fileName));
  return f.existsSync() && f.lengthSync() == file.expectedBytes;
}

/// 下载 [files] 到 [dir] 并逐个校验字节数与 SHA-256；不符的文件删掉并抛 [FormatException]（下次重下）。
/// 流里是下载器的进度事件；[urlCandidates] / [createClient] 只给测试注入本地服务器。
///
/// 取消订阅 = 取消：上游下载器是 `async*`，取消在下一块数据处生效，它在 `finally`
/// 里关连接、留 `.part`；订阅的 `cancel()` 等这一步跑完才返回，所以
/// `ModelAssetManager` 等它返回后放出单飞键时旧写者已经退出（BUG-3693 那类）。
Stream<ModelDownloadEvent> downloadMusicAnalysisModels(
  Directory dir,
  List<MusicAnalysisModelFile> files, {
  List<String> Function(DownloadableModelFile file)? urlCandidates,
  HttpClient Function()? createClient,
}) async* {
  if (!dir.existsSync()) await dir.create(recursive: true);
  final ModelFileDownloader downloader = ModelFileDownloader(
    urlCandidates: urlCandidates ?? musicAnalysisModelUrlCandidates,
    createClient: createClient,
  );
  yield* downloader.downloadAll(
    files: files,
    targetDir: dir,
    isReady: (File f) => files.any(
      (MusicAnalysisModelFile m) =>
          p.basename(f.path) == m.fileName && f.lengthSync() == m.expectedBytes,
    ),
  );
  for (final MusicAnalysisModelFile file in files) {
    await _verifyModel(File(p.join(dir.path, file.fileName)), file);
  }
}

/// 离线包与在线清单使用相同的摘要。先在同一文件系统完成整批校验，
/// 再发布到引擎目录，失败绝不删除用户选中的原文件。
Stream<ModelDownloadEvent> importMusicAnalysisModels(
  Directory dir,
  List<MusicAnalysisModelFile> files,
  List<String> paths,
) async* {
  await dir.create(recursive: true);
  // Windows 对刚移出的文件可能仍持有目录句柄。用同目录的独占临时文件，
  // 只清理未发布的候选，成功的 rename 之后不用再删临时目录。
  final Map<MusicAnalysisModelFile, File> pending =
      <MusicAnalysisModelFile, File>{};
  final Random random = Random.secure();
  try {
    for (final MusicAnalysisModelFile file in files) {
      final String? source = paths
          .where((String path) => p.basename(path) == file.fileName)
          .firstOrNull;
      final File input = File(source ?? p.join(dir.path, file.fileName));
      if (await input.length() != file.expectedBytes) {
        throw FormatException('Invalid size: ${file.fileName}');
      }
      final File candidate = await File(
        p.join(dir.path, '.${file.fileName}.${random.nextInt(1 << 32)}.import'),
      ).create(exclusive: true);
      pending[file] = candidate;
      await input.openRead().pipe(candidate.openWrite());
      await _verifyModel(candidate, file);
    }
    for (final MusicAnalysisModelFile file in files) {
      await pending[file]!.rename(p.join(dir.path, file.fileName));
      pending.remove(file);
    }
  } finally {
    for (final File candidate in pending.values) {
      if (await candidate.exists()) {
        await candidate.delete();
      }
    }
  }
}

Future<void> _verifyModel(File candidate, MusicAnalysisModelFile file) async {
  final String actual = await ffcSha256File(candidate.path);
  if (actual != file.sha256) {
    await candidate.delete();
    throw FormatException('${file.fileName}: sha256 $actual != ${file.sha256}');
  }
}
