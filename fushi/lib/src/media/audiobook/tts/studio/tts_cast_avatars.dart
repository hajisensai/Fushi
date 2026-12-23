/// 角色头像：图片存在 `<db>/tts_cast/avatars/`，选角表 / 系列档案只记文件名（与声音同样分
/// 「本书 / 系列」两层，见 [TtsCast.avatarOf]）。播放时的群唱气泡动画用它当说话人头像。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart' show FileImage, ImageProvider;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart' show EpubImageRef;
import 'package:fushi_engine/epub/opened_epub_book.dart' show OpenedEpubBook;
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart'
    show TtsVoiceScope;
import 'package:fushi/src/reader/illustration_aspect_probe.dart';
import 'package:fushi/src/reader/reader_collection_volumes.dart'
    show openImportedEpubForPeek;
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 裁剪时源图的解码边长上限（像素）：框一张脸要留够细节。
const int kTtsCastAvatarSourceMaxPixels = 2048;

/// 存盘的头像边长上限（像素）。
const int kTtsCastAvatarMaxPixels = 512;

/// 「从书中插画选」最多列几张。
const int kTtsCastAvatarBookImageLimit = 200;

/// 头像图片目录。
Directory ttsCastAvatarDirFor(AudioProductionHost host) => Directory(
  p.join(
    AppStorageArea.ttsCast.pathUnder(host.databaseDirectory.path),
    'avatars',
  ),
);

/// 把裁好的 [source] 缩到 [kTtsCastAvatarMaxPixels] 以内存进 [dir]，返回记进选角表的文件名（每次一个新名字，换头像后图片缓存
/// 不会留着旧的）。
Future<String> saveTtsCastAvatar(Directory dir, File source) async {
  await dir.create(recursive: true);
  final String name = '${DateTime.now().microsecondsSinceEpoch}.png';
  final String path = p.join(dir.path, name);
  final ui.Codec codec = await ui.instantiateImageCodecWithSize(
    await ui.ImmutableBuffer.fromUint8List(await source.readAsBytes()),
    getTargetSize: (int width, int height) {
      final int side = math.min(
        math.max(width, height),
        kTtsCastAvatarMaxPixels,
      );
      return width >= height
          ? ui.TargetImageSize(width: side)
          : ui.TargetImageSize(height: side);
    },
  );
  final ui.Image image = (await codec.getNextFrame()).image;
  codec.dispose();
  final ByteData? png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final File tmp = File('$path.tmp');
  await tmp.writeAsBytes(png!.buffer.asUint8List(), flush: true);
  await tmp.rename(path);
  return name;
}

/// [name] 对应的图片；名字越出 [dir] 或文件不在时为 null（按没设头像处理）。
File? ttsCastAvatarFile(Directory dir, String? name) {
  if (name == null) return null;
  final String? path = PathContainment.local(dir.path).untrustedTarget(name);
  if (path == null) return null;
  final File file = File(path);
  return file.existsSync() ? file : null;
}

/// 删掉不再用的头像图片；删不掉的留着，不影响使用。
Future<void> deleteTtsCastAvatar(Directory dir, String name) async {
  try {
    await ttsCastAvatarFile(dir, name)?.delete();
  } on FileSystemException {
    // 正被占用：留下一张小图。
  }
}

/// 给 [speaker] 设头像（[avatar] 为 null = 移除）。写哪一层与声音同规则（`setTtsCastVoice`）；
/// 移除：写系列时两层都清；只写本书时清本书的，本书没设（显示的是系列的）才清系列的。
/// 返回系列档案是否要存。
bool setTtsCastAvatar({
  required TtsCast cast,
  required SeriesCastProfile? series,
  required String speaker,
  required String? avatar,
  required TtsVoiceScope scope,
}) {
  if (avatar == null) {
    final bool own = cast.avatars.remove(speaker) != null;
    if (own && scope == TtsVoiceScope.book) return false;
    return series?.voices.avatars.remove(speaker) != null;
  }
  if (series == null || scope == TtsVoiceScope.book) {
    cast.avatars[speaker] = avatar;
    return false;
  }
  series.voices.avatars[speaker] = avatar;
  cast.avatars.remove(speaker);
  cast.series = series.voices;
  return true;
}

/// 设了头像的说话人：编号 → 图。[agents] 是说话人 → 编号（`audiobookAgentIndex`）。
Map<int, ImageProvider> ttsCastAvatarImages(
  TtsCast cast,
  Directory dir,
  Map<String, int> agents,
) => <int, ImageProvider>{
  for (final MapEntry<String, int> e in agents.entries)
    if (ttsCastAvatarFile(dir, cast.avatarOf(e.key)) case final File file)
      e.value: FileImage(file),
};

/// 这本书里能拿来框头像的图（含封面）。
Future<List<String>> loadTtsCastAvatarSources(
  FushiDatabase db,
  EpubBookRow row,
) async {
  final String? extractDir = rootRegistry.tryResolveNullable(row.extractDir);
  if (extractDir == null || extractDir.isEmpty) return const <String>[];
  final OpenedEpubBook opened = await openImportedEpubForPeek(
    db,
    uid: row.uid,
    extractDir: extractDir,
    title: row.title,
  );
  return computeWithRoots(scanTtsCastAvatarSources, (
    extractDir: extractDir,
    srcs: <String>[for (final EpubImageRef r in await opened.images()) r.src],
  ));
}

/// isolate 入口：书里能拿来框头像的图（书序、去重，跳过外字之类的行内小图和越界路径）。
List<String> scanTtsCastAvatarSources(
  ({String extractDir, List<String> srcs}) args,
) {
  final PathContainment root = PathContainment.local(args.extractDir);
  final Map<String, String> paths = <String, String>{};
  for (final String src in args.srcs) {
    final String? path = root.untrustedTarget(src);
    if (path != null) paths.putIfAbsent(p.canonicalize(path), () => path);
  }
  final Map<String, ImagePixelSize> sizes = probeIllustrationSizes(
    paths.values.toList(),
  );
  return <String>[
    for (final String path in paths.values)
      if (sizes[path] case final ImagePixelSize size
          when !isInlineSizedImage(size))
        path,
  ].take(kTtsCastAvatarBookImageLimit).toList();
}
