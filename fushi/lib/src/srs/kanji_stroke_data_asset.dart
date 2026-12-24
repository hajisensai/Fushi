/// 汉字笔顺数据（拍板台 MrB2IVwbj_）的下载与落盘：KanjiVG 发布包按需下载一次、解成
/// 按字的 SVG 文件。读数据走 `kanji_stroke_library.dart`。
///
/// - 安装经全应用唯一的 `ModelAssetManager`（[KanjiStrokeDataAsset]）：单飞、进度、失败
///   原因、取消与别的本机资产同一套，设置页、复习卡面同时要也只下一份。
/// - 下载钉在 [kKanjiVgManifest]（版本、字节数、sha256）：下完校验，再在后台 isolate 里
///   只解出 `kanji/<5 位码位>.svg` 到暂存目录，整目录改名落位，最后写完成标记
///   （[_markerName]，内容是版本号）。标记在且版本对 = 就绪；没有中间态。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_compute/fushi_compute.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/model_assets/model_asset_manager.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:meta/meta.dart' show immutable, visibleForOverriding;
import 'package:path/path.dart' as p;

import 'package:fushi/src/srs/kanji_strokes.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 下载包的钉死信息。
@immutable
class KanjiVgManifest {
  const KanjiVgManifest({
    required this.release,
    required this.url,
    required this.bytes,
    required this.sha256,
  });

  final String release;
  final String url;
  final int bytes;
  final String sha256;
}

/// KanjiVG 主包（只含标准字形，不含异体字）。换版本时三项一起改，CDN 地址
/// （[kKanjiVgCdnBase]）随 [kKanjiVgRelease] 自动跟上。
const KanjiVgManifest kKanjiVgManifest = KanjiVgManifest(
  release: kKanjiVgRelease,
  url:
      'https://github.com/KanjiVG/kanjivg/releases/download/'
      '$kKanjiVgRelease/kanjivg-20260714-main.zip',
  bytes: 12650667,
  sha256: 'b5df6cd2bc249dd49b8041eb99e38ba9f8dc6b9ea57962a80084b4a315d1a7fc',
);

/// 笔顺数据在 `ModelAssetManager` 上的单飞键。
const String kKanjiStrokeAssetId = 'kanji-strokes';

/// 下载时等响应头、以及两个数据块之间允许的最长停顿。
const Duration kKanjiStrokeStallTimeout = Duration(seconds: 30);

const String _markerName = '.complete';
const String _svgDirName = 'kanji';

/// 数据根目录（区域 [AppStorageArea.kanjiStrokes]）。
Future<Directory> kanjiStrokeRootDirectory() =>
    AppPaths.areaDirectory(AppStorageArea.kanjiStrokes);

/// 解好的 SVG 所在目录（`<根>/<版本>/kanji`）。
String kanjiStrokeSvgDirOf(String root) =>
    p.join(root, kKanjiVgManifest.release, _svgDirName);

String _markerOf(String root) =>
    p.join(root, kKanjiVgManifest.release, _markerName);

/// 当前版本的数据是否已就绪（完成标记在且版本号对得上）。
Future<bool> kanjiStrokeDataReady(String root) async {
  final File marker = File(_markerOf(root));
  try {
    return await marker.exists() &&
        (await marker.readAsString()).trim() == kKanjiVgManifest.release;
  } on FileSystemException {
    return false;
  }
}

/// 笔顺数据在 `ModelAssetManager` 上的 provider：就绪判据是完成标记，安装是「下载包 →
/// 校验 → 解包 → 落位 → 写标记」。
class KanjiStrokeDataAsset extends ModelAsset {
  KanjiStrokeDataAsset({
    required this.root,
    HttpClient Function()? clientFactory,
    this.stallTimeout = kKanjiStrokeStallTimeout,
    this.manifest = kKanjiVgManifest,
  }) : _clientFactory = clientFactory ?? createAppHttpClient;

  /// 数据根目录。
  final String root;
  final HttpClient Function() _clientFactory;
  final Duration stallTimeout;
  final KanjiVgManifest manifest;

  @override
  String get id => kKanjiStrokeAssetId;

  @override
  Future<ModelAssetReadiness> readiness() async => ModelAssetReadiness(
    ready: await kanjiStrokeDataReady(root),
    totalBytes: manifest.bytes,
  );

  /// 取消立刻停：取消订阅时强关连接，卡在读响应的下载体以连接错误醒来、走 finally 删暂存。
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
            _installKanjiStrokeData(
              client: opened,
              root: root,
              manifest: manifest,
              stallTimeout: stallTimeout,
            ).listen(
              (int received) => out.add(
                ModelAssetItemProgress(
                  item: p.basename(manifest.url),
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
          // 强关连接后下载体以连接错误收尾：这就是取消本身。
        }
      },
    );
    return out.stream;
  }
}

Stream<int> _installKanjiStrokeData({
  required HttpClient client,
  required String root,
  required KanjiVgManifest manifest,
  required Duration stallTimeout,
}) async* {
  final Directory releaseDir = Directory(p.join(root, manifest.release));
  final File zip = File(p.join(root, '${manifest.release}.zip.part'));
  final Directory staging = Directory(
    p.join(root, '${manifest.release}.staging'),
  );
  try {
    await Directory(root).create(recursive: true);
    final HttpClientRequest request = await client.getUrl(
      Uri.parse(manifest.url),
    );
    request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
    final HttpClientResponse response = await request.close().timeout(
      stallTimeout,
    );
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('KanjiVG download HTTP ${response.statusCode}');
    }
    final IOSink sink = zip.openWrite();
    bool sinkClosed = false;
    try {
      int received = 0;
      await for (final List<int> chunk in response.timeout(stallTimeout)) {
        received += chunk.length;
        if (received > manifest.bytes) {
          throw StateError('KanjiVG archive exceeds manifest size');
        }
        sink.add(chunk);
        yield received;
      }
      sinkClosed = true;
      await sink.close();
      if (received != manifest.bytes ||
          await ffcSha256File(zip.path) != manifest.sha256) {
        throw StateError('KanjiVG archive failed manifest validation');
      }
    } finally {
      if (!sinkClosed) await sink.close();
    }
    if (await staging.exists()) await staging.delete(recursive: true);
    final String zipPath = zip.path;
    final String stagingPath = staging.path;
    final int extracted = await runIsolateWithRoots(
      () => _extractKanjiSvgs(zipPath, stagingPath),
    );
    if (extracted == 0) {
      throw StateError('KanjiVG archive contains no stroke files');
    }
    // 换版 / 重装：旧的同版本目录（标记缺失的半成品）整个换掉。
    if (await releaseDir.exists()) await releaseDir.delete(recursive: true);
    await staging.rename(releaseDir.path);
    await File(
      p.join(releaseDir.path, _markerName),
    ).writeAsString(manifest.release, flush: true);
  } finally {
    client.close(force: true);
    if (await zip.exists()) await zip.delete();
    if (await staging.exists()) await staging.delete(recursive: true);
  }
}

final RegExp _svgFileName = RegExp(r'^[0-9a-f]{5}\.svg$');

/// 后台 isolate：经原生 `ffcArchiveExtractSync` 从 [zipPath] 就地解出 `.svg` 条目到
/// [stagingDir]，再只清理 `kanji/<5 位码位>.svg` 之外的异体字或多余条目，避免逐文件搬移
/// 数千个 SVG。返回保留的单字 SVG 个数。
int _extractKanjiSvgs(String zipPath, String stagingDir) {
  ffcArchiveExtractSync(
    zipPath,
    stagingDir,
    includeExtensions: const <String>{'.svg'},
  );
  final Directory root = Directory(stagingDir);
  if (!root.existsSync()) return 0;
  for (final FileSystemEntity top in root.listSync(followLinks: false)) {
    if (top is Directory && p.basename(top.path) == _svgDirName) continue;
    top.deleteSync(recursive: true);
  }
  final Directory kanjiDir = Directory(p.join(stagingDir, _svgDirName));
  if (!kanjiDir.existsSync()) return 0;
  int count = 0;
  for (final FileSystemEntity entity in kanjiDir.listSync(followLinks: false)) {
    if (entity is File && _svgFileName.hasMatch(p.basename(entity.path))) {
      count++;
    } else {
      entity.deleteSync(recursive: true);
    }
  }
  return count;
}
