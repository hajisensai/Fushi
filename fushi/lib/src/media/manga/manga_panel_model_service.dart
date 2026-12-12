import 'dart:async';
import 'dart:io';

import 'package:fushi/src/media/manga/manga_panel_detector.dart';
import 'package:fushi/src/model_assets/app_model_assets.dart';
import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/manga/panel_detection.dart';
import 'package:fushi_engine/media/manga/panel_model_manifest.dart';
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/ocr/ocr_host_bindings.dart';
import 'package:fushi_engine/ocr/ocr_inference.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:meta/meta.dart' show visibleForOverriding;

class MangaPanelModelStatus {
  const MangaPanelModelStatus({
    required this.available,
    required this.bytes,
    this.error,
  });

  final bool available;
  final int bytes;
  final String? error;
}

/// 模型文件修订号：每次下载并校验通过后 +1。阅读页缓存「模型不可用」时记下当时的
/// 修订号，号变了就重试建检测器——这样无论从设置页还是制卡对话框下载，开着的书都能
/// 立刻用上，又不必每次检测都对整份模型重算 sha256。
int mangaPanelModelRevision = 0;

Future<Directory> mangaPanelModelDirectory() async {
  final Directory root = await enginePaths.supportRootDirectory();
  return Directory(EngineStorageArea.mangaPanelDetector.pathUnder(root.path));
}

Future<File> mangaPanelModelFile() async {
  final Directory dir = await mangaPanelModelDirectory();
  return File(
    '${dir.path}${Platform.pathSeparator}${kMangaPanelModelManifest.fileName}',
  );
}

Future<MangaPanelModelStatus> mangaPanelModelStatus() async {
  if (!kMangaPanelModelManifest.isVerified) {
    return const MangaPanelModelStatus(
      available: false,
      bytes: 0,
      error: 'panel model release asset is not verified',
    );
  }
  final File file = await mangaPanelModelFile();
  if (!await file.exists()) {
    return const MangaPanelModelStatus(available: false, bytes: 0);
  }
  final int bytes = await file.length();
  if (bytes != kMangaPanelModelManifest.bytes) {
    return MangaPanelModelStatus(
      available: false,
      bytes: bytes,
      error: 'model size mismatch',
    );
  }
  final String digest = await _sha256(file);
  return MangaPanelModelStatus(
    available: digest == kMangaPanelModelManifest.sha256,
    bytes: bytes,
    error: digest == kMangaPanelModelManifest.sha256
        ? null
        : 'model checksum mismatch',
  );
}

/// 模型下载时等响应头、以及两个数据块之间允许的最长停顿（整体不设限）。
const Duration kMangaPanelModelStallTimeout = Duration(seconds: 30);

/// 分镜模型在 `ModelAssetManager` 上的单飞键（一份目录一个）。
const String kMangaPanelModelAssetId = 'manga-panel';

/// 下载分镜模型（经全应用 `modelAssets` 单飞），逐块产出已收字节数。
///
/// 设置页、阅读页的高级制卡、制卡对话框三个入口都调这里，写的是同一个
/// `<模型>.part`：已在下时只挂上去（先补一条当前进度），不另起写者——单飞、
/// 「取消后等旧写者收尾再放出单飞键」都归 [ModelAssetManager]（以前这里自带一套
/// 进程级单飞表与次序信号）。**监听方取消订阅（离开页面）不停下载**；要停用
/// [cancelMangaPanelModelDownload]。[clientFactory] / [stallTimeout] 只对发起那一次生效。
Stream<int> downloadMangaPanelModel({
  HttpClient Function()? clientFactory,
  Duration stallTimeout = kMangaPanelModelStallTimeout,
  ModelAssetManager? assets,
}) => (assets ?? modelAssets)
    .ensure(
      MangaPanelModelAsset(
        clientFactory: clientFactory,
        stallTimeout: stallTimeout,
      ),
    )
    .where((ModelAssetProgress p) => p.currentItem != null)
    .map((ModelAssetProgress p) => p.receivedBytes);

/// 接回进行中的分镜模型下载（页面初始化时用，不发起下载）；没在下时为 null。
Stream<int>? attachMangaPanelModelDownload({ModelAssetManager? assets}) =>
    (assets ?? modelAssets)
        .attach(kMangaPanelModelAssetId)
        ?.where((ModelAssetProgress p) => p.currentItem != null)
        .map((ModelAssetProgress p) => p.receivedBytes);

/// 停掉分镜模型下载：强关连接、等下载体删完 `.part` 才返回。
Future<void> cancelMangaPanelModelDownload({ModelAssetManager? assets}) =>
    (assets ?? modelAssets).cancel(kMangaPanelModelAssetId);

/// 分镜模型在 `ModelAssetManager` 上的 provider：就绪判据是 [mangaPanelModelStatus]
/// （字节数 + sha256），安装是一次 HTTP 下载。
class MangaPanelModelAsset extends ModelAsset {
  MangaPanelModelAsset({
    HttpClient Function()? clientFactory,
    this.stallTimeout = kMangaPanelModelStallTimeout,
  }) : _clientFactory = clientFactory ?? createAppHttpClient;

  final HttpClient Function() _clientFactory;
  final Duration stallTimeout;

  @override
  String get id => kMangaPanelModelAssetId;

  @override
  Future<ModelAssetReadiness> readiness() async {
    final MangaPanelModelStatus status = await mangaPanelModelStatus();
    return ModelAssetReadiness(
      ready: status.available,
      totalBytes: kMangaPanelModelManifest.bytes,
    );
  }

  /// 取消立刻停（拍板台 design-nmv-fyi-tail ⑤）：取消订阅时先强关这次下载的连接，
  /// 卡在等响应头 / 等数据的下载体当场以连接错误醒来、走 finally 删 `.part`；
  /// 取消的 Future 等下载体真正退出才完成（管理器据此放出单飞键，新那次不会被旧
  /// 那次的清理删掉暂存文件）。async* 的取消只在下一次 yield 时生效，单靠
  /// cancel 要等到下一块数据或停顿超时。
  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() {
    late final StreamController<ModelAssetItemProgress> out;
    HttpClient? client;
    StreamSubscription<int>? body;
    out = StreamController<ModelAssetItemProgress>(
      onListen: () {
        final HttpClient opened = client = _clientFactory();
        body =
            _downloadMangaPanelModelOnce(
              client: opened,
              stallTimeout: stallTimeout,
            ).listen(
              (int received) => out.add(
                ModelAssetItemProgress(
                  item: kMangaPanelModelManifest.fileName,
                  receivedBytes: received,
                ),
              ),
              onError: out.addError,
              onDone: () => unawaited(out.close()),
            );
      },
      onCancel: () async {
        client?.close(force: true);
        try {
          await body?.cancel();
        } on IOException {
          // 强关连接后，卡在读响应的下载体以连接错误醒来、跑完 finally（删
          // `.part`）退出：这个错误就是取消本身，不是下载失败。
        }
      },
    );
    return out.stream;
  }
}

Stream<int> _downloadMangaPanelModelOnce({
  required HttpClient client,
  Duration stallTimeout = kMangaPanelModelStallTimeout,
}) async* {
  // 连接从头到尾归这一次下载体所有：任何一步抛出都在最外层 finally 里关掉。
  // 任何失败都删掉 `.part`；连接卡住（[stallTimeout] 内一个字节都没来）以
  // [TimeoutException] 结束，不让设置页永远停在「下载中」。
  try {
    if (!kMangaPanelModelManifest.isVerified) {
      throw StateError('panel model manifest has no verified release digest');
    }
    final Directory dir = await mangaPanelModelDirectory();
    await dir.create(recursive: true);
    final File target = File(
      '${dir.path}${Platform.pathSeparator}${kMangaPanelModelManifest.fileName}',
    );
    final File part = File('${target.path}.part');
    final HttpClientRequest request = await client.getUrl(
      Uri.parse(kMangaPanelModelManifest.assetUrl),
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
    final HttpClientResponse response = await request.close().timeout(
      stallTimeout,
    );
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('model download HTTP ${response.statusCode}');
    }
    IOSink? sink = part.openWrite();
    bool verified = false;
    try {
      int received = 0;
      await for (final List<int> chunk in response.timeout(stallTimeout)) {
        received += chunk.length;
        if (received > kMangaPanelModelManifest.bytes!) {
          throw StateError('model exceeds manifest size');
        }
        sink.add(chunk);
        yield received;
      }
      await sink.close();
      sink = null;
      if (received != kMangaPanelModelManifest.bytes ||
          await _sha256(part) != kMangaPanelModelManifest.sha256) {
        throw StateError('downloaded panel model failed manifest validation');
      }
      verified = true;
    } finally {
      await sink?.close();
      if (!verified && await part.exists()) await part.delete();
    }
    // A retry may be replacing a corrupt file. Windows rename does not replace
    // an existing target, so remove only this verified-path target immediately
    // before the atomic move.
    if (await target.exists()) await target.delete();
    await part.rename(target.path);
    mangaPanelModelRevision++;
  } finally {
    client.close(force: true);
  }
}

Future<PanelDetector?> createMangaPanelDetector() async {
  final MangaPanelModelStatus status = await mangaPanelModelStatus();
  if (!status.available) return null;
  final OcrSessionFactory Function()? builder = ocrSessionFactoryBuilder;
  if (builder == null) return null;
  final OcrSessionFactory factory = builder();
  final File model = await mangaPanelModelFile();
  final OcrSession session = await factory.createSession(
    model.path,
    providers: <OcrExecutionProvider>[OcrExecutionProvider.cpu],
  );
  return OnnxPanelDetector(
    session,
    modelRevision: kMangaPanelModelManifest.revision,
  );
}

Future<String> _sha256(File file) => ffcSha256File(file.path);

void installMangaPanelDetectorFactory() {
  mangaPanelDetectorFactory = createMangaPanelDetector;
}
