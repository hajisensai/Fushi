/// 「选角 + 角色头像」进出导出包的落盘部分：漫画包与有声书包共用。记录怎么换写、怎么合并在
/// 引擎的 `cast_avatar_package.dart`。
///
/// 导出：[planCastAvatarExport] 收集几层头像用到的图片 → [CastAvatarExport.files] 进包、
/// [CastAvatarExport.pack] 改写每一层。
///
/// 导入：[CastAvatarImport.open] 核对暂存目录里的图片并给每张起本机新名字 →
/// [CastAvatarImport.unpack] 改写每一层 → 并进本机档案 → 存盘之前 [CastAvatarImport.install]
/// 只复制真正被引用的图片；没存成就 [CastAvatarImport.discard]。
///
/// 表情图跟着头像走：包内名是 `<头像包内名>.<表情>.png`（与本机同一写法），名字由头像名推出，
/// 不进记录；配额不够时先保头像。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart' show computeWithRoots;
import 'package:fushi_engine/tts/cast/cast_avatar_package.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/cast/cast_avatar_origins.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart'
    show BookMood;
import 'package:fushi/src/reader/illustration_aspect_probe.dart';

/// 能进出包的头像：是图片、边长不离谱、放得进配额。返回路径 → 字节数，按 [paths] 的顺序。
Map<String, int> _acceptedImages(List<String> paths) {
  final Map<String, ImagePixelSize> sizes = probeIllustrationSizes(paths);
  final CastAvatarPackageQuota quota = CastAvatarPackageQuota();
  final Map<String, int> out = <String, int>{};
  for (final String path in paths) {
    final ImagePixelSize? size = sizes[path];
    if (size == null ||
        size.width > kCastAvatarPackageMaxSide ||
        size.height > kCastAvatarPackageMaxSide) {
      continue;
    }
    final int bytes = File(path).lengthSync();
    if (quota.take(bytes)) out[path] = bytes;
  }
  return out;
}

/// 一次导出里的头像。
class CastAvatarExport {
  const CastAvatarExport._(
    this.files,
    this._names,
    this._volumeIds,
    this._origins,
  );

  /// 进包的头像张数（不含表情图）。
  int get count => _names.length;

  /// 包内路径 → 源图片绝对路径（头像与表情图）。
  final Map<String, String> files;
  final Map<String, String> _names;
  final Map<String, String> _volumeIds;
  final Map<String, CastAvatarOrigin> _origins;

  /// 把一层头像（本书选角表 / 系列档案的 `avatars`）换成包内写法。
  CastAvatars pack(CastAvatars avatars) => packCastAvatars(
    avatars,
    names: _names,
    volumeIds: _volumeIds,
    origins: _origins,
  );
}

/// 收集 [layers] 用到的图片。[volumeIds] 是一起导出的书（bookKey）→ 包内卷标。图片已经不在
/// 或不能用的头像不进包（本机也显示不出它）。
Future<CastAvatarExport> planCastAvatarExport(
  AudioProductionHost host,
  List<CastAvatars> layers, {
  required Map<String, String> volumeIds,
}) async {
  final Directory dir = ttsCastAvatarDirFor(host);
  final Map<String, String> paths = <String, String>{
    for (final String name in castAvatarFiles(layers))
      if (ttsCastAvatarFile(dir, name) case final File file) name: file.path,
  };
  final Map<String, Map<BookMood, File>> reactions =
      <String, Map<BookMood, File>>{
        for (final String name in paths.keys)
          name: ttsCastReactionFiles(dir, name),
      };
  final Map<String, int> accepted = paths.isEmpty
      ? const <String, int>{}
      : await computeWithRoots(_acceptedImages, <String>[
          ...paths.values,
          for (final Map<BookMood, File> shots in reactions.values)
            for (final File shot in shots.values) shot.path,
        ]);
  final Map<String, String> names = <String, String>{};
  final Map<String, String> files = <String, String>{};
  paths.forEach((String name, String path) {
    final String packed = castAvatarPackageName(
      names.length + 1,
      p.extension(name),
    );
    if (!accepted.containsKey(path) || !isCastAvatarPackageName(packed)) return;
    names[name] = packed;
    files['$kCastAvatarPackageDir/$packed'] = path;
    reactions[name]!.forEach((BookMood mood, File shot) {
      if (!accepted.containsKey(shot.path)) return;
      files['$kCastAvatarPackageDir/${ttsCastReactionName(packed, mood)}'] =
          shot.path;
    });
  });
  return CastAvatarExport._(files, names, volumeIds, <String, CastAvatarOrigin>{
    for (final String book in castAvatarBooks(layers))
      if (!volumeIds.containsKey(book))
        book: ?await castAvatarOriginOf(host, book),
  });
}

/// 一次导入里的头像。
class CastAvatarImport {
  CastAvatarImport._(
    this._dir,
    this._names,
    this._sources,
    this._reactions,
    this._volumes,
  );

  final Directory _dir;

  /// 包内图片名 → 本机新文件名。
  final Map<String, String> _names;

  /// 本机新文件名 → 暂存里的图片。
  final Map<String, File> _sources;

  /// 本机新文件名 → 它在暂存里的表情图。
  final Map<String, Map<BookMood, File>> _reactions;
  final Map<String, CastAvatarPackageVolume> _volumes;

  /// 核对解在 [stagingDir] 里的头像图片。[layers] 是包里各层的记录（只看它们引用到的图片），
  /// [volumes] 是包内卷标 → 导入后的去向。
  static Future<CastAvatarImport> open(
    AudioProductionHost host, {
    required Directory stagingDir,
    required List<CastAvatars> layers,
    required Map<String, CastAvatarPackageVolume> volumes,
  }) async {
    final Directory dir = ttsCastAvatarDirFor(host);
    final String root = p.join(
      stagingDir.path,
      p.joinAll(kCastAvatarPackageDir.split('/')),
    );
    final Map<String, String> paths = <String, String>{
      for (final String name in castAvatarFiles(layers))
        if (isCastAvatarPackageName(name)) name: p.join(root, name),
    };
    final Map<String, Map<BookMood, File>> shots =
        <String, Map<BookMood, File>>{
          for (final String name in paths.keys)
            name: ttsCastReactionFiles(Directory(root), name),
        };
    final Map<String, int> accepted = paths.isEmpty
        ? const <String, int>{}
        : await computeWithRoots(_acceptedImages, <String>[
            ...paths.values,
            for (final Map<BookMood, File> moods in shots.values)
              for (final File shot in moods.values) shot.path,
          ]);
    final int stamp = DateTime.now().microsecondsSinceEpoch;
    final Map<String, String> names = <String, String>{};
    final Map<String, File> sources = <String, File>{};
    final Map<String, Map<BookMood, File>> reactions =
        <String, Map<BookMood, File>>{};
    paths.forEach((String name, String path) {
      if (!accepted.containsKey(path)) return;
      final String local = '${stamp}_$name';
      names[name] = local;
      sources[local] = File(path);
      reactions[local] = <BookMood, File>{
        for (final MapEntry<BookMood, File> e in shots[name]!.entries)
          if (accepted.containsKey(e.value.path)) e.key: e.value,
      };
    });
    return CastAvatarImport._(dir, names, sources, reactions, volumes);
  }

  /// 把包里的一层头像换成本机写法。
  CastAvatars unpack(CastAvatars packed) =>
      unpackCastAvatars(packed, names: _names, volumes: _volumes);

  /// [layers]（合并之后、即将存盘的几层）引用到的、这次导入带来的图片名。
  List<String> usedBy(Iterable<CastAvatars> layers) =>
      castAvatarFiles(layers).where(_sources.containsKey).toList();

  /// 把 [names]（[usedBy]）连同表情图复制进本机头像目录；中途失败时已复制的删掉再抛。
  Future<void> install(List<String> names) async {
    if (names.isEmpty) return;
    try {
      await _dir.create(recursive: true);
      for (final String name in names) {
        await _sources[name]!.copy(p.join(_dir.path, name));
        for (final MapEntry<BookMood, File> e in _reactions[name]!.entries) {
          await e.value.copy(
            p.join(_dir.path, ttsCastReactionName(name, e.key)),
          );
        }
      }
    } catch (_) {
      await discard(names);
      rethrow;
    }
  }

  /// 删掉 [install] 进来的图片（记录没存成）。
  Future<void> discard(List<String> names) async {
    for (final String name in names) {
      await deleteTtsCastAvatar(_dir, name);
    }
  }
}

/// 撤销导入：[names] 里不再被 [layers]（撤销之后的几层）引用的图片删掉。
Future<void> deleteUnusedCastAvatars(
  AudioProductionHost host,
  Iterable<String> names,
  Iterable<CastAvatars> layers,
) async {
  final Directory dir = ttsCastAvatarDirFor(host);
  final Set<String> used = castAvatarFiles(layers);
  for (final String name in names) {
    if (!used.contains(name)) await deleteTtsCastAvatar(dir, name);
  }
}
