/// 角色头像的图片：存在 `<db>/tts_cast/avatars/`，选角表 / 系列档案只记文件名与起用的卷章
/// （[CastAvatar]，与声音同样分「本书 / 系列」两层）。播放时的群唱气泡动画用它当说话人头像。
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart' show ImageProvider;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart' show EpubImageRef;
import 'package:fushi_engine/epub/opened_epub_book.dart' show OpenedEpubBook;
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_origins.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart';
import 'package:fushi/src/reader/illustration_aspect_probe.dart';
import 'package:fushi/src/reader/reader_collection_volumes.dart'
    show openImportedEpubForPeek;
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/cover_image.dart' show resizedFileImage;

/// 裁剪时源图的解码边长上限（像素）：框一张脸要留够细节。
const int kTtsCastAvatarSourceMaxPixels = 2048;

/// 存盘的头像边长上限（像素）。
const int kTtsCastAvatarMaxPixels = 512;

/// 「从书中插画选」最多列几张。
const int kTtsCastAvatarBookImageLimit = 200;

/// 头像图片目录。
Directory ttsCastAvatarDirFor(AudioProductionHost host) => Directory(
  p.join(
    EngineStorageArea.ttsCast.pathUnder(host.databaseDirectory.path),
    'avatars',
  ),
);

/// 把裁好的 [source] 缩到 [kTtsCastAvatarMaxPixels] 以内存进 [dir]，
/// 返回记进选角表的文件名（每次一个新名字，图片缓存不会串）。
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

/// 播到 [book] 的 [section] 时，设了头像的说话人：编号 → 图。[agents] 是说话人 → 编号
/// （`audiobookAgentIndex`），[volumes] 是系列各卷的先后。
Map<int, ImageProvider> ttsCastAvatarImages(
  TtsCast cast,
  Directory dir,
  Map<String, int> agents, {
  required String book,
  required int section,
  required List<String> volumes,
}) {
  final Map<int, ImageProvider> portraits = <int, ImageProvider>{};
  final Map<BookReaction, ImageProvider> reactions =
      <BookReaction, ImageProvider>{};
  for (final MapEntry<String, int> e in agents.entries) {
    final String? name = cast
        .avatarAt(e.key, book: book, section: section, volumes: volumes)
        ?.file;
    final File? file = ttsCastAvatarFile(dir, name);
    if (file == null) continue;
    portraits[e.value] = resizedFileImage(file);
    // 同目录可选原作截图，例如 123.png.smile.png。不借用其他角色的图。
    for (final BookMood mood in BookMood.values) {
      final File? shot = ttsCastAvatarFile(dir, '$name.${mood.name}.png');
      if (shot != null) reactions[(e.value, mood)] = resizedFileImage(shot);
    }
  }
  return BookPortraits(portraits, reactions);
}

/// 系列里的一卷。
typedef TtsCastVolume = ({String bookKey, String title});

/// 这本书所属系列的各卷，按系列顺序；不属于系列时只有它自己。系列里等着某一卷导入的头像
/// （[CastAvatar.isPending]），那一卷已经在系列里的顺带对上（[series] 就地更新）——书可以从
/// 任何入口进书库，所以在用到各卷先后的这里对，不挂在某个导入流程上。
Future<List<TtsCastVolume>> loadTtsCastVolumes(
  AudioProductionHost host,
  String bookKey,
  SeriesCastProfile? series,
) async {
  final List<String> keys = series == null
      ? <String>[bookKey]
      : await seriesMemberBooks(host, series.seriesKey);
  if (series != null) {
    final Directory dir = ttsCastAvatarDirFor(host);
    for (final String name in await resolvePendingSeriesAvatars(
      host,
      series,
      keys,
    )) {
      await deleteTtsCastAvatar(dir, name);
    }
  }
  return <TtsCastVolume>[
    for (final String key
        in keys.contains(bookKey) ? keys : <String>[...keys, bookKey])
      (
        bookKey: key,
        title: (await host.database.getEpubBook(key))?.title ?? '',
      ),
  ];
}

/// 书里的一张图和它所在的章（封面算第 0 章）。
typedef TtsCastBookImage = ({String path, int section});

/// 这本书里能拿来框头像的图（含封面）。
Future<List<TtsCastBookImage>> loadTtsCastAvatarSources(
  FushiDatabase db,
  String bookKey,
) async {
  final EpubBookRow? row = await db.getEpubBook(bookKey);
  final String? extractDir = rootRegistry.tryResolveNullable(row?.extractDir);
  if (row == null || extractDir == null || extractDir.isEmpty) {
    return const <TtsCastBookImage>[];
  }
  final OpenedEpubBook opened = await openImportedEpubForPeek(
    db,
    uid: row.uid,
    extractDir: extractDir,
    title: row.title,
  );
  return computeWithRoots(scanTtsCastAvatarSources, (
    extractDir: extractDir,
    images: <({String src, int section})>[
      for (final EpubImageRef r in await opened.images())
        (src: r.src, section: math.max(0, r.chapterIndex)),
    ],
  ));
}

/// isolate 入口：书里能拿来框头像的图（书序、去重，跳过外字之类的行内小图和越界路径）。
List<TtsCastBookImage> scanTtsCastAvatarSources(
  ({String extractDir, List<({String src, int section})> images}) args,
) {
  final PathContainment root = PathContainment.local(args.extractDir);
  final Map<String, TtsCastBookImage> found = <String, TtsCastBookImage>{};
  for (final ({String src, int section}) image in args.images) {
    final String? path = root.untrustedTarget(image.src);
    if (path == null) continue;
    found.putIfAbsent(
      p.canonicalize(path),
      () => (path: path, section: image.section),
    );
  }
  final Map<String, ImagePixelSize> sizes = probeIllustrationSizes(<String>[
    for (final TtsCastBookImage image in found.values) image.path,
  ]);
  return <TtsCastBookImage>[
    for (final TtsCastBookImage image in found.values)
      if (sizes[image.path] case final ImagePixelSize size
          when !isInlineSizedImage(size))
        image,
  ].take(kTtsCastAvatarBookImageLimit).toList();
}
