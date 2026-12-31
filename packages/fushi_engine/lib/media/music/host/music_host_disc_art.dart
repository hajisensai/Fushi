/// 互联 host 端的盘面扫描图：按 app 曲库同一份规则（`music_disc_art_scan.dart`）认出来，缩到够画的大小给
/// 对端（拍板台 gY3P4b3h5q）。
///
/// 文件名认得出的当场就给；认不出、要逐张按内容判的（编号扫图）解码慢，放后台判，先把已经知道的给
/// 对端并说还没完。结论按文件身份记着，每张图只判一次。
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fushi_compute/fushi_compute.dart' show FushiComputeImage;
import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/media/image_kernels.dart';
import 'package:fushi_engine/media/music/music_disc_art_scan.dart';

/// 给对端的盘面图长边上限：扫描原图常有几十 MB，唱片在屏幕上用不到那么大。
const int kMusicHostDiscArtLongEdge = 1600;

/// 一张专辑的盘面图；[stamp] 随文件变，对端据此知道要不要重取。
typedef MusicHostDiscImage = ({String path, String stamp});

class MusicHostDiscArt {
  MusicHostDiscArt({
    MusicDiscFaceSampler? sampler,
    MusicDiscFaceVerdicts? verdicts,
  }) : _sampler = sampler ?? sampleMusicDiscFaceNative,
       _verdicts = verdicts ?? MemoryMusicDiscFaceVerdicts();

  final MusicDiscFaceSampler _sampler;
  final MusicDiscFaceVerdicts _verdicts;

  Map<String, MusicHostDiscImage> _images =
      const <String, MusicHostDiscImage>{};
  Future<void>? _judging;

  /// 正在后台判的那一轮（测试等它判完）。
  Future<void>? get judging => _judging;

  /// 上一次 [find] 认出的图。
  MusicHostDiscImage? imageOf(String albumUid) => _images[albumUid];

  /// 在 [albums]（专辑 uid → 标题与曲目路径）的目录里找盘面图；目录每次现列。
  Future<({Map<String, MusicHostDiscImage> found, bool pending})> find(
    Map<String, ({String title, List<String> trackPaths})> albums,
  ) async {
    final Map<String, List<String>> roots = <String, List<String>>{
      for (final MapEntry<String, ({String title, List<String> trackPaths})> e
          in albums.entries)
        e.key: musicAlbumDiscArtRoots(e.value.trackPaths),
    };
    final Map<String, MusicDiscRootScan> scans = await scanMusicDiscArtRoots(
      <String>{for (final List<String> r in roots.values) ...r}.toList(),
    );
    await _verdicts.ensureLoaded();
    final Map<String, MusicDiscArtHit?> hits = <String, MusicDiscArtHit?>{};
    final List<List<MusicDiscFaceFile>> undecided = <List<MusicDiscFaceFile>>[];
    for (final MapEntry<String, MusicDiscRootScan> e in scans.entries) {
      MusicDiscArtHit? hit = e.value.hit;
      if (hit == null) {
        for (final MusicDiscFaceFile f in e.value.faceCandidates) {
          final bool? face = _verdicts.faceVerdict(f.path, f.stamp);
          if (face == null) {
            undecided.add(e.value.faceCandidates);
            break;
          }
          if (face) {
            hit = (path: f.path, score: kMusicDiscFaceScore);
            break;
          }
        }
      }
      hits[e.key] = hit;
    }
    if (undecided.isNotEmpty) {
      _judging ??= _judge(undecided).whenComplete(() => _judging = null);
    }
    final Map<String, String> found = shareMusicDiscArtAcrossVersions(
      found: bestMusicDiscArtByAlbum(roots, (String root) => hits[root]),
      albums: albums,
    );
    _images = <String, MusicHostDiscImage>{
      for (final MapEntry<String, String> e in found.entries)
        if (await musicDiscArtFileStamp(e.value)
            case final MusicDiscArtFileStamp s)
          e.key: (path: e.value, stamp: '${s.size}-${s.modifiedMs}'),
    };
    return (found: _images, pending: undecided.isNotEmpty);
  }

  Future<void> _judge(List<List<MusicDiscFaceFile>> roots) async {
    try {
      for (final List<MusicDiscFaceFile> candidates in roots) {
        await judgeMusicDiscFaces(
          candidates,
          verdicts: _verdicts,
          sampler: _sampler,
        );
      }
    } on Object catch (e, st) {
      engineLog.log('MusicHostDiscArt.judge', e, st);
    }
  }

  /// [albumUid] 的盘面图字节；[find] 没认出过 / 文件没了为 null。
  Future<Uint8List?> read(String albumUid) async {
    final String? path = _images[albumUid]?.path;
    return path == null ? null : runIsolateWithRoots(() => _fitted(path));
  }
}

/// 缩到 [kMusicHostDiscArtLongEdge] 以内；带透明的（抠好的 cdart.png）与本来就小的给原图。
Uint8List? _fitted(String path) {
  final Uint8List bytes;
  try {
    bytes = File(path).readAsBytesSync();
  } on FileSystemException {
    return null;
  }
  final ({int width, int height, Object format})? info = probeImageNative(
    bytes,
  );
  if (info == null) return bytes;
  final int longest = math.max(info.width, info.height);
  if (longest <= kMusicHostDiscArtLongEdge) return bytes;
  int fit(int side) =>
      math.max(1, (side * kMusicHostDiscArtLongEdge / longest).round());
  return FushiComputeImage.instance.fitJpeg(
        bytes,
        width: fit(info.width),
        height: fit(info.height),
        quality: 88,
      ) ??
      bytes;
}
