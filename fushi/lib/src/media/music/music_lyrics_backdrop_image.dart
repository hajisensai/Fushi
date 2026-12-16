/// 歌词页的自选背景图（反馈 z4z3oO-4Il）：用户挑一张图片，复制进 app 数据目录
/// `music_lyrics_backdrop/`，歌词页背景选「图片」时铺它。
///
/// 只存一张；原文件不长期引用（安卓 / iOS 的文件选择器交回的是缓存副本）。图片是设备
/// 本地数据，不进备份 / 同步，也不存成偏好——「有没有图」就是目录里有没有文件，所以没有
/// 路径型偏好键。背景样式偏好（`music_lyrics_backdrop_style = image`）跟到一台没有图的
/// 设备上时，背景照旧铺专辑封面。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, visibleForTesting;
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 认的图片扩展名（不带点、小写；Flutter 能解的）。
const Set<String> kMusicLyricsBackdropImageExtensions = <String>{
  'png',
  'jpg',
  'jpeg',
  'webp',
  'gif',
  'bmp',
};

/// 库里图片文件名的前缀：`backdrop_<毫秒时间戳>.<扩展名>`。每次换图换文件名，图片缓存
/// （按路径记）不会拿到上一张。
const String _kFilePrefix = 'backdrop_';

/// 复制中的临时文件后缀（复制完改名去掉；[MusicLyricsBackdropImageStore.load] 清残留）。
const String _kTmp = '.tmp';

/// 自选背景图库。[root] 是 `music_lyrics_backdrop` 目录；app 里用
/// [MusicLyricsBackdropImageStore.open]。
class MusicLyricsBackdropImageStore {
  MusicLyricsBackdropImageStore(this.root);

  final Directory root;

  final ValueNotifier<String?> _image = ValueNotifier<String?>(null);

  /// 当前这张图的绝对路径；null = 没选过（或已移除）。[load] / [import] / [clear] 更新。
  ValueListenable<String?> get image => _image;

  static Future<MusicLyricsBackdropImageStore>? _shared;

  /// app 数据目录下的共享实例（已读过目录）。目录解析失败时不缓存这次失败，下次重试。
  static Future<MusicLyricsBackdropImageStore> open() {
    final Future<MusicLyricsBackdropImageStore>? shared = _shared;
    if (shared != null) return shared;
    final Future<MusicLyricsBackdropImageStore> opening = _openShared();
    _shared = opening;
    unawaited(
      opening.then<void>(
        (MusicLyricsBackdropImageStore _) {},
        onError: (Object _) {
          if (identical(_shared, opening)) _shared = null;
        },
      ),
    );
    return opening;
  }

  static Future<MusicLyricsBackdropImageStore> _openShared() async {
    final Directory support = await AppPaths.platformSupportRootDirectory();
    final MusicLyricsBackdropImageStore store = MusicLyricsBackdropImageStore(
      Directory(AppStorageArea.musicLyricsBackdrop.pathUnder(support.path)),
    );
    await store.load();
    return store;
  }

  /// 测试用：换掉 / 清掉共享实例。
  @visibleForTesting
  static void debugSetShared(MusicLyricsBackdropImageStore? store) {
    _shared = store == null
        ? null
        : Future<MusicLyricsBackdropImageStore>.value(store);
  }

  static bool _isImageFile(String path) {
    final String name = p.basename(path);
    final String ext = p.extension(name);
    return name.startsWith(_kFilePrefix) &&
        ext.length > 1 &&
        kMusicLyricsBackdropImageExtensions.contains(
          ext.substring(1).toLowerCase(),
        );
  }

  /// 库里文件名中的毫秒时间戳；不是本库的文件名为 null。
  static int? _stampOf(String path) => int.tryParse(
    p.basenameWithoutExtension(path).substring(_kFilePrefix.length),
  );

  Future<List<File>> _files() async {
    if (!root.existsSync()) return <File>[];
    final List<File> files = <File>[
      await for (final FileSystemEntity e in root.list())
        if (e is File && _isImageFile(e.path)) e,
    ];
    // 文件名里是毫秒时间戳：按名字降序 = 最新的在前（长度不同时长的更新）。
    files.sort((File a, File b) {
      final String an = p.basename(a.path);
      final String bn = p.basename(b.path);
      final int byLength = bn.length.compareTo(an.length);
      return byLength != 0 ? byLength : bn.compareTo(an);
    });
    return files;
  }

  /// 读目录：最新的一张是当前图；更早的（上次换图删到一半留下的）与复制到一半的
  /// `.tmp` 顺手删掉。
  Future<void> load() async {
    if (root.existsSync()) {
      await for (final FileSystemEntity e in root.list()) {
        final String name = p.basename(e.path);
        if (e is File &&
            name.startsWith(_kFilePrefix) &&
            name.endsWith(_kTmp)) {
          await e.delete();
        }
      }
    }
    final List<File> files = await _files();
    for (final File stale in files.skip(1)) {
      await stale.delete();
    }
    _image.value = files.isEmpty ? null : files.first.path;
  }

  /// 把 [sourcePath] 复制进库当作当前图（替换原来那张），返回库里的路径。扩展名不是
  /// [kMusicLyricsBackdropImageExtensions] 里的抛 [ArgumentError]。
  Future<String> import(String sourcePath) async {
    final String ext = p.extension(sourcePath).toLowerCase();
    if (ext.length < 2 ||
        !kMusicLyricsBackdropImageExtensions.contains(ext.substring(1))) {
      throw ArgumentError.value(sourcePath, 'sourcePath', 'not an image file');
    }
    await root.create(recursive: true);
    final List<File> old = await _files();
    // 时间戳严格大于现有最新那张：同一毫秒里换两次图（或系统时钟回拨）也换得到新路径，
    // 图片缓存（按路径记）不会拿到上一张，「最新 = 名字最大」也一直成立。
    final int? newest = old.isEmpty ? null : _stampOf(old.first.path);
    final int now = DateTime.now().millisecondsSinceEpoch;
    final int stamp = newest != null && newest >= now ? newest + 1 : now;
    final String target = p.join(root.path, '$_kFilePrefix$stamp$ext');
    // 先写临时名再改名：复制到一半被杀时目录里不会多出一张半截的「当前图」。
    final File tmp = await File(sourcePath).copy('$target$_kTmp');
    await tmp.rename(target);
    _image.value = target;
    for (final File f in old) {
      if (f.path != target) await f.delete();
    }
    return target;
  }

  /// 移除当前图。
  Future<void> clear() async {
    final List<File> files = await _files();
    _image.value = null;
    for (final File f in files) {
      await f.delete();
    }
  }
}
