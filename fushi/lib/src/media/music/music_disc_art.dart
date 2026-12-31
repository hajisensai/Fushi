/// 专辑目录里的盘面扫描图（设计稿 M3：带盘面图的专辑画成「封面 + 唱片」色块）。
///
/// 抓轨 / 扫图目录的常见习惯：盘面图与音频放在同一目录（`disc.jpg` / `cd.png` /
/// `cdart.png` / `Disc 1.jpg` / `label.jpg`），或收在扫图子目录里（`Scans/CD.jpg`、
/// `Artwork/disc1.png`、`Scans/Disc/01.jpg`）。识别规则是纯函数
/// （[musicDiscArtScore] / [pickMusicDiscArt]），文件系统只在 [MusicDiscArtIndex] 里碰。
///
/// **按内容认**（2026-11-21，BUG-5057）：VCB-Studio 等
/// 压制组的扫图目录只有编号（`Scans/01.webp`、`SCAN_06.webp`、`BK/Scan 120.jpg`），
/// 文件名里没有盘面词。文件名认不出时，扫图目录里的图按内容判（[isMusicDiscFace]）：
/// 近似正方形、四角是均匀背景、中心孔透出背景、圆周内外反差明显——即「平放扫描的
/// 一张光盘」。像素判据是纯函数，解码在 [sampleMusicDiscFace]（引擎按 96×96 降采样
/// 解码，不在 Dart 堆里解整张大图）。
///
/// **存放方式**：不落库，按专辑目录现场列目录识别。`media_images`
/// （`MediaImageKind.discArt`）的单一归属 CHECK 只允许合集 / 视频两种归属，挂不到
/// `music_albums` 上（`music_tables.dart` 的 `coverPath` 注释同一原因）。列目录便宜，
/// 每个进程第一次读快照时重列一次（文件增删立即生效）；贵的是解码——按内容判扫图与
/// 量盘面几何——两者按图片文件（路径 + 大小 + 修改时间）落盘缓存在
/// [MusicDiscArtStore]（app 缓存目录；BUG-5311：原先只在进程里，冷启动每次重解码，
/// 唱片要等一会才出来）。
/// 现场识别只读本地目录：远程来源（SFTP / WebDAV / 服务器）的专辑不认盘面图；已配对设备的由那台
/// 设备自己认好（引擎里同一份规则，`music_disc_art_scan.dart`），这边只取图（[MusicRemoteDiscArt]）。
library;

import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show SynchronousFuture, ValueNotifier, immutable, visibleForTesting;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/music_disc_art_store.dart';
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/media/music/music_disc_art_scan.dart';

export 'package:fushi_engine/media/music/music_disc_art_scan.dart';

/// [MusicDiscFaceSampler] 的默认实现：先只读图头拿宽高（不是近似正方形就不解码），
/// 再让引擎按 [kMusicDiscFaceSampleSize] 降采样解码（JPEG / WebP 走解码器的缩放
/// 解码，几十兆像素的扫图也不在 Dart 堆里展开）。读不了 / 解不了为 null。
///
/// [size] 是降采样边长；[squareOnly] 为 false 时不按宽高比提前放弃（量盘面几何
/// [MusicDiscFaceGeometryCache] 用：已认定是盘面的图照样要量）。
Future<MusicDiscFaceSample?> sampleMusicDiscFace(
  String path, {
  int size = kMusicDiscFaceSampleSize,
  bool squareOnly = true,
}) async {
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromFilePath(path);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final int width = descriptor.width;
    final int height = descriptor.height;
    if (width <= 0 || height <= 0) return null;
    if (squareOnly && !isMusicDiscFaceAspect(width, height)) return null;
    codec = await descriptor.instantiateCodec(
      targetWidth: size,
      targetHeight: size,
    );
    image = (await codec.getNextFrame()).image;
    final ByteData? data = await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    if (data == null) return null;
    return MusicDiscFaceSample(
      sourceWidth: width,
      sourceHeight: height,
      size: size,
      rgba: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  } on Object {
    // 损坏 / 不支持的图片、读不了的文件：不当盘面，不打断其余识别。
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// 已配对设备上一张专辑的盘面图：[path] 是它在本机缓存里的位置（不一定已在），[fetch] 取到那里、
/// 取不到（对方离线 / 图没了）回 false。
typedef MusicRemoteDiscArt = ({String path, Future<bool> Function() fetch});

/// 曲库的盘面图索引：专辑 uid → 盘面扫描图的本地路径。
///
/// 按专辑目录（[musicAlbumDiscArtRoots]）在后台 isolate 里列目录识别，结果按目录
/// 缓存在进程里：曲库快照每次重读（播放计数等表变更也会触发）只扫没见过的目录。
/// 用户重扫曲库 / 加了文件夹后调 [invalidate]，下次重读时重新列目录。按内容判扫图
/// 的结论另按图片文件落盘（[MusicDiscArtStore]），重列 / 冷启动时文件没变就不再解码。
class MusicDiscArtIndex {
  MusicDiscArtIndex._();

  static final MusicDiscArtIndex instance = MusicDiscArtIndex._();

  final Map<String, MusicDiscArtHit?> _byRoot = <String, MusicDiscArtHit?>{};

  /// 曲库当前的盘面图（专辑 uid → 图路径）：曲库页每次读完快照、[resolve] 出结果后
  /// 发布到这里（[publish]），是这份映射的唯一持有处。曲库网格、推荐页「最近播放」、
  /// 「继续收听」都读它：没有盘面图的专辑不在里面，就不画唱片（不造假唱片）。
  final ValueNotifier<Map<String, String>> albums =
      ValueNotifier<Map<String, String>>(const <String, String>{});

  Map<String, String> _local = const <String, String>{};
  Map<String, MusicRemoteDiscArt> _remote =
      const <String, MusicRemoteDiscArt>{};

  /// 取不到的远端盘面图（路径），下次 [publishRemote] 前不再画。
  final Set<String> _unavailable = <String>{};
  final Map<String, Future<bool>> _fetching = <String, Future<bool>>{};

  /// 发布本机曲库的盘面图映射；内容没变不通知。
  void publish(Map<String, String> found) {
    _local = found;
    _publish();
  }

  /// 发布已配对设备上的盘面图（专辑 uid → 图；同一张专辑本机有自己的图就用本机的）。
  /// 图在第一次要画时才取（[ensureFile]），取不到的那张撤下、照没有盘面图画。
  void publishRemote(Map<String, MusicRemoteDiscArt> found) {
    _remote = found;
    _unavailable.clear();
    _publish();
  }

  void _publish() {
    final Map<String, String> found = <String, String>{
      for (final MapEntry<String, MusicRemoteDiscArt> e in _remote.entries)
        if (!_unavailable.contains(e.value.path)) e.key: e.value.path,
      ..._local,
    };
    final Map<String, String> current = albums.value;
    if (current.length == found.length &&
        found.entries.every(
          (MapEntry<String, String> e) => current[e.key] == e.value,
        )) {
      return;
    }
    albums.value = Map<String, String>.unmodifiable(found);
  }

  MusicRemoteDiscArt? _remoteOf(String path) {
    for (final MusicRemoteDiscArt r in _remote.values) {
      if (r.path == path) return r;
    }
    return null;
  }

  /// [path] 是远端的盘面图、还没取到本机。
  bool awaitsFile(String path) =>
      _remoteOf(path) != null && !File(path).existsSync();

  /// 画 [path] 之前先保证文件在；远端的现取，取不到为 false（并撤下这张）。
  Future<bool> ensureFile(String path) {
    if (!awaitsFile(path)) return SynchronousFuture<bool>(true);
    return _fetching.putIfAbsent(path, () => _fetch(path));
  }

  Future<bool> _fetch(String path) async {
    bool ok = false;
    try {
      ok = await _remoteOf(path)!.fetch();
    } finally {
      unawaited(_fetching.remove(path));
      if (!ok) {
        _unavailable.add(path);
        _publish();
      }
    }
    return ok;
  }

  /// 缓存代数：[invalidate] 加一。进行中的 [resolve] 若在它之前起扫，扫完的结果
  /// 是重扫前的目录状态，不写回缓存（否则会把旧结果塞回刚清空的缓存）。
  int _generation = 0;

  /// 丢掉缓存（重扫 / 加文件夹后）。
  void invalidate() {
    _generation++;
    _byRoot.clear();
  }

  /// 按内容判盘面时读图的实现（测试换成不碰引擎解码的假实现）。
  @visibleForTesting
  MusicDiscFaceSampler sampler = sampleMusicDiscFace;

  /// [tracksByAlbum]：专辑 uid → 该专辑曲目的路径。返回有盘面图的专辑。
  Future<Map<String, String>> resolve(
    Map<String, List<String>> tracksByAlbum,
  ) async {
    final int startGeneration = _generation;
    final Map<String, List<String>> rootsByAlbum = <String, List<String>>{
      for (final MapEntry<String, List<String>> e in tracksByAlbum.entries)
        e.key: musicAlbumDiscArtRoots(e.value),
    };
    final List<String> unknown = <String>{
      for (final List<String> roots in rootsByAlbum.values)
        for (final String r in roots)
          if (!_byRoot.containsKey(r)) r,
    }.toList(growable: false);
    final Map<String, MusicDiscRootScan> listed = unknown.isEmpty
        ? const <String, MusicDiscRootScan>{}
        : await scanMusicDiscArtRoots(unknown);
    if (listed.isNotEmpty) {
      await MusicDiscArtStore.instance.ensureLoaded();
      _forgetStaleVerdicts(listed);
    }
    // 文件名认不出的根目录，扫图按内容判（解码交给引擎，逐张串行，不并发解大图）。
    final Map<String, MusicDiscArtHit?> scanned = <String, MusicDiscArtHit?>{};
    for (final MapEntry<String, MusicDiscRootScan> e in listed.entries) {
      scanned[e.key] =
          e.value.hit ??
          (e.value.faceCandidates.isEmpty
              ? null
              : await judgeMusicDiscFaces(
                  e.value.faceCandidates,
                  verdicts: MusicDiscArtStore.instance,
                  sampler: sampler,
                ));
    }
    final int generation = _generation;
    if (unknown.isNotEmpty && generation == startGeneration) {
      _byRoot.addAll(scanned);
    }
    final Map<String, String> out = bestMusicDiscArtByAlbum(
      rootsByAlbum,
      (String root) =>
          scanned.containsKey(root) ? scanned[root] : _byRoot[root],
    );
    // 发布前先把落盘的几何认领进进程缓存：卡片首帧就按真实盘面画，不再等解码。
    await MusicDiscFaceGeometryCache.instance.preload(out.values.toSet());
    return out;
  }

  /// 重新列过的根目录里、已不再是候选的图（删了 / 改名 / 改由文件名命中）：落盘结论
  /// 一并去掉，缓存不随曲库变动无限长。
  void _forgetStaleVerdicts(Map<String, MusicDiscRootScan> listed) {
    // 本轮所有重列根的候选取并集：同一张图可能同时落在两个嵌套根（`Album` 与
    // `Album/CD2`）的扫描范围里，只要任一根还把它当候选就留着，不能拿离它最近的
    // 那个根单独判（否则那个根改由文件名命中时，外层根的候选结论每次启动都被删、
    // 每次都重解码）。
    final Set<String> live = <String>{
      for (final MusicDiscRootScan scan in listed.values)
        for (final MusicDiscFaceFile f in scan.faceCandidates) f.path,
    };
    MusicDiscArtStore.instance.removeFaceVerdictsWhere((String path) {
      if (live.contains(path)) return false;
      // 候选最深在根下三层（`Scans/Disc/01.jpg`）。
      String dir = p.dirname(path);
      for (int depth = 0; depth < 3; depth++) {
        if (listed.containsKey(dir)) return true;
        // 离它最近的根是本轮没重列的已知根（另一张专辑的嵌套目录）：结论归那个根
        // 管，这轮不动。
        if (_byRoot.containsKey(dir)) return false;
        final String parent = p.dirname(dir);
        if (parent == dir) break;
        dir = parent;
      }
      return false;
    });
  }
}

/// 印刷区外径占盘径的比例：CD 规格可印刷区最大直径 116mm / 盘径 120mm。外面那
/// 1～2mm 是透明塑料边，平放扫描时透出底板，画出来就是盘外一圈白（用户
/// 2026-11-22：「外面还是白色」）。
const double kMusicDiscPrintFraction = 116 / 120;

/// 中心轴孔半径占印刷区半径的比例：轴孔直径 15mm / 印刷区直径 116mm。
const double kMusicDiscSpindleFraction = 15 / 116;

/// 透明轮毂外缘（印刷区内缘）占印刷区半径比例的下限：量不出时也取它。留出轴孔
/// 外一圈夹持环。
const double kMusicDiscHubMinFraction = 0.18;

/// 透明轮毂外缘占印刷区半径比例的上限：规格可印刷区最小内径 46mm 再放一点。
const double kMusicDiscHubMaxFraction = 0.42;

/// 量盘面几何时的降采样边长（1 个采样像素 ≈ 盘径的 0.4%）。
const int kMusicDiscGeometrySampleSize = 256;

/// 盘面扫描图里光盘的位置（用户 2026-11-22：「没有对准」）：扫描图里的盘不一定在
/// 图片正中、也不一定内切（扫描仪底板留边不均），按内切圆裁出来转动会晃、外圈
/// 露白。
///
/// 坐标都是原图的比例：[centerX] / [radiusX] 按原图宽，[centerY] / [radiusY]
/// 按原图高（非正方形扫图也能直接换算）。半径是**印刷区**半径（已去掉透明塑料边）。
/// [hubFraction] 是印刷区内缘 / 印刷区半径：内缘以内是透明轮毂，画成透明。
@immutable
class MusicDiscFaceGeometry {
  const MusicDiscFaceGeometry({
    required this.centerX,
    required this.centerY,
    required this.radiusX,
    required this.radiusY,
    required this.hubFraction,
  });

  /// 量不出时的退路：盘内切于原图（[width] × [height]），印刷区按规格比例。
  factory MusicDiscFaceGeometry.inscribed(int width, int height) {
    if (width <= 0 || height <= 0) return fallback;
    final double r = math.min(width, height) / 2 * kMusicDiscPrintFraction;
    return MusicDiscFaceGeometry(
      centerX: 0.5,
      centerY: 0.5,
      radiusX: r / width,
      radiusY: r / height,
      hubFraction: kMusicDiscHubMinFraction,
    );
  }

  /// 原图读不了时的退路（正方形内切）。
  static const MusicDiscFaceGeometry fallback = MusicDiscFaceGeometry(
    centerX: 0.5,
    centerY: 0.5,
    radiusX: 0.5 * kMusicDiscPrintFraction,
    radiusY: 0.5 * kMusicDiscPrintFraction,
    hubFraction: kMusicDiscHubMinFraction,
  );

  final double centerX;
  final double centerY;
  final double radiusX;
  final double radiusY;
  final double hubFraction;

  @override
  bool operator ==(Object other) =>
      other is MusicDiscFaceGeometry &&
      other.centerX == centerX &&
      other.centerY == centerY &&
      other.radiusX == radiusX &&
      other.radiusY == radiusY &&
      other.hubFraction == hubFraction;

  @override
  int get hashCode =>
      Object.hash(centerX, centerY, radiusX, radiusY, hubFraction);

  @override
  String toString() =>
      'MusicDiscFaceGeometry(c: ${centerX.toStringAsFixed(4)}, '
      '${centerY.toStringAsFixed(4)}, r: ${radiusX.toStringAsFixed(4)}, '
      '${radiusY.toStringAsFixed(4)}, hub: ${hubFraction.toStringAsFixed(3)})';
}

/// 与背景色的距离超过它算「盘上的像素」（印刷色远在它以外）。
const double _kDiscInkDistance = 36;

/// 量 [sample] 里光盘的位置（[MusicDiscFaceGeometry]）；量不出（全图都是背景、
/// 或盘上像素的外接框不像圆）为 null。纯函数。
///
/// - 背景色：内切圆外（r > 1.1）各通道中位数，同 [isMusicDiscFace]；
/// - 盘的外接框：盘上像素（离背景色 > 36）占本行 / 本列 2% 以上的行列范围，其
///   中心即盘心、半宽半高的均值即盘半径（含透明塑料边——边上有反光与阴影，离
///   背景色不近）。印刷区半径按规格比例 [kMusicDiscPrintFraction] 收进去；
/// - 轮毂：以盘心为圆心逐圈（1 个采样像素宽）统计盘上像素占比，从 0.06 半径往外
///   第一圈「本圈及往外 3 圈都 ≥ 85%」的再往外一圈就是印刷区内缘（孔边阴影那种一两圈宽的
///   细环不算）；量不出或越界按 [kMusicDiscHubMinFraction] /
///   [kMusicDiscHubMaxFraction] 夹住。
MusicDiscFaceGeometry? measureMusicDiscFace(MusicDiscFaceSample sample) {
  final int n = sample.size;
  final Uint8List px = sample.rgba;
  if (n < 32 || px.length < n * n * 4) return null;
  if (sample.sourceWidth <= 0 || sample.sourceHeight <= 0) return null;
  final double c = (n - 1) / 2;
  final double half = n / 2;

  final List<int> rs = <int>[];
  final List<int> gs = <int>[];
  final List<int> bs = <int>[];
  for (int y = 0; y < n; y++) {
    for (int x = 0; x < n; x++) {
      final double dx = x - c;
      final double dy = y - c;
      if (math.sqrt(dx * dx + dy * dy) / half <= 1.1) continue;
      final int i = (y * n + x) * 4;
      rs.add(px[i]);
      gs.add(px[i + 1]);
      bs.add(px[i + 2]);
    }
  }
  if (rs.isEmpty) return null;
  int median(List<int> v) => (v..sort())[v.length ~/ 2];
  final int br = median(rs);
  final int bg = median(gs);
  final int bb = median(bs);

  final Uint8List ink = Uint8List(n * n);
  final List<int> rowInk = List<int>.filled(n, 0);
  final List<int> colInk = List<int>.filled(n, 0);
  const double limit = _kDiscInkDistance * _kDiscInkDistance;
  for (int y = 0; y < n; y++) {
    for (int x = 0; x < n; x++) {
      final int i = (y * n + x) * 4;
      final int dr = px[i] - br;
      final int dg = px[i + 1] - bg;
      final int db = px[i + 2] - bb;
      if (dr * dr + dg * dg + db * db > limit) {
        ink[y * n + x] = 1;
        rowInk[y]++;
        colInk[x]++;
      }
    }
  }
  final int need = math.max(2, (n * 0.02).floor());
  final int top = rowInk.indexWhere((int v) => v >= need);
  final int left = colInk.indexWhere((int v) => v >= need);
  if (top < 0 || left < 0) return null;
  final int bottom = rowInk.lastIndexWhere((int v) => v >= need);
  final int right = colInk.lastIndexWhere((int v) => v >= need);

  // 采样坐标（像素 i 占 [i, i+1)）→ 原图像素：非正方形原图两轴缩放不同。
  final double sx = sample.sourceWidth / n;
  final double sy = sample.sourceHeight / n;
  final double cx = (left + right + 1) / 2;
  final double cy = (top + bottom + 1) / 2;
  final double rx = (right - left + 1) / 2 * sx;
  final double ry = (bottom - top + 1) / 2 * sy;
  final double ratio = rx / ry;
  if (ratio < 0.9 || ratio > 1 / 0.9) return null;
  final double outer = (rx + ry) / 2;
  if (outer < math.min(sample.sourceWidth, sample.sourceHeight) * 0.2) {
    return null;
  }

  // 逐圈盘上像素占比（圈宽 = 1 个采样像素）。
  final double step = math.max(sx, sy);
  final int rings = (outer / step).floor() + 2;
  final List<int> total = List<int>.filled(rings, 0);
  final List<int> hit = List<int>.filled(rings, 0);
  for (int y = 0; y < n; y++) {
    final double dy = (y + 0.5 - cy) * sy;
    for (int x = 0; x < n; x++) {
      final double dx = (x + 0.5 - cx) * sx;
      final int ring = (math.sqrt(dx * dx + dy * dy) / step).floor();
      if (ring >= rings) continue;
      total[ring]++;
      hit[ring] += ink[y * n + x];
    }
  }
  bool dense(int ring) =>
      ring >= rings || (total[ring] > 0 && hit[ring] / total[ring] >= 0.85);
  double? innerEdge;
  for (int ring = 0; ring < rings; ring++) {
    final double r = ring * step;
    if (r < outer * 0.06) continue;
    if (r > outer * 0.5) break;
    if (dense(ring) && dense(ring + 1) && dense(ring + 2) && dense(ring + 3)) {
      // 判到的那圈常还掺着轮毂的底板色（半个采样像素），再往外一圈才是干净的印刷。
      innerEdge = r + step;
      break;
    }
  }
  final double print = outer * kMusicDiscPrintFraction;
  final double hub = innerEdge == null
      ? kMusicDiscHubMinFraction
      : (innerEdge / print).clamp(
          kMusicDiscHubMinFraction,
          kMusicDiscHubMaxFraction,
        );
  return MusicDiscFaceGeometry(
    centerX: cx / n,
    centerY: cy / n,
    radiusX: print / sample.sourceWidth,
    radiusY: print / sample.sourceHeight,
    hubFraction: hub,
  );
}

/// 盘面扫描图的几何缓存（路径 → [MusicDiscFaceGeometry]）：每张图量一次，进程内
/// 缓存，并按图片文件身份落盘（[MusicDiscArtStore]），冷启动文件没变就不再解码。
/// 曲库卡、播放页、CD 详情页共用。
class MusicDiscFaceGeometryCache {
  MusicDiscFaceGeometryCache._();

  static final MusicDiscFaceGeometryCache instance =
      MusicDiscFaceGeometryCache._();

  final Map<String, MusicDiscFaceGeometry> _done =
      <String, MusicDiscFaceGeometry>{};
  final Map<String, Future<MusicDiscFaceGeometry>> _pending =
      <String, Future<MusicDiscFaceGeometry>>{};

  /// 读图降采样的实现（测试换成不碰引擎解码的假实现）。
  @visibleForTesting
  MusicDiscFaceSampler sampler = _sampleForGeometry;

  static Future<MusicDiscFaceSample?> _sampleForGeometry(String path) =>
      sampleMusicDiscFace(
        path,
        size: kMusicDiscGeometrySampleSize,
        squareOnly: false,
      );

  /// 已量好的几何；还没量为 null。
  MusicDiscFaceGeometry? peek(String path) => _done[path];

  /// 量 [path]（同一路径只量一次）。读不了 / 量不出给退路几何，不抛。
  Future<MusicDiscFaceGeometry> load(String path) {
    final MusicDiscFaceGeometry? done = _done[path];
    if (done != null) return SynchronousFuture<MusicDiscFaceGeometry>(done);
    return _pending.putIfAbsent(path, () => _measure(path));
  }

  /// 把 [paths] 落盘过、文件没变的几何认领进进程缓存（[peek] 随即可用）；没量过 /
  /// 文件变了的不量（等 [load]）。
  Future<void> preload(Set<String> paths) async {
    final List<String> todo = <String>[
      for (final String path in paths)
        if (!_done.containsKey(path)) path,
    ];
    if (todo.isEmpty) return;
    final MusicDiscArtStore store = MusicDiscArtStore.instance;
    await store.ensureLoaded();
    for (final String path in todo) {
      final MusicDiscArtFileStamp? stamp = await musicDiscArtFileStamp(path);
      if (stamp == null) continue;
      final MusicDiscFaceGeometry? g = _fromStore(store.geometry(path, stamp));
      if (g != null) _done.putIfAbsent(path, () => g);
    }
  }

  Future<MusicDiscFaceGeometry> _measure(String path) async {
    final MusicDiscArtStore store = MusicDiscArtStore.instance;
    await store.ensureLoaded();
    final MusicDiscArtFileStamp? stamp = await musicDiscArtFileStamp(path);
    MusicDiscFaceGeometry? geometry = stamp == null
        ? null
        : _fromStore(store.geometry(path, stamp));
    if (geometry == null) {
      final MusicDiscFaceSample? sample = await sampler(path);
      geometry = sample == null
          ? MusicDiscFaceGeometry.fallback
          : await runIsolateWithRoots(() => measureMusicDiscFace(sample)) ??
                MusicDiscFaceGeometry.inscribed(
                  sample.sourceWidth,
                  sample.sourceHeight,
                );
      // 读不了的图（sample 为 null）不落盘：可能只是暂时读不到（移动盘未挂）。
      if (stamp != null && sample != null) {
        store.putGeometry(path, stamp, <double>[
          geometry.centerX,
          geometry.centerY,
          geometry.radiusX,
          geometry.radiusY,
          geometry.hubFraction,
        ]);
      }
    }
    _done[path] = geometry;
    _pending.remove(path);
    return geometry;
  }

  static MusicDiscFaceGeometry? _fromStore(List<double>? g) => g == null
      ? null
      : MusicDiscFaceGeometry(
          centerX: g[0],
          centerY: g[1],
          radiusX: g[2],
          radiusY: g[3],
          hubFraction: g[4],
        );

  /// 丢掉缓存（扫图文件被替换后）。
  @visibleForTesting
  void invalidate() {
    _done.clear();
    _pending.clear();
  }
}
