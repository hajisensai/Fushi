/// 内嵌封面 → 图片文件的有上限磁盘缓存：锁屏媒体卡、桌面小组件、iOS 实时活动 / macOS 菜单栏、
/// 双屏伴屏都只收图片文件，只有内嵌封面的歌先在这里落成一张图再交给它们。全 App 只有这一份
/// 「内嵌封面写成文件给窗口外用」的实现，消费方不直接用它，经 `MusicSession.surfaceCover` 拿
/// （那里统一做 NSFW / 上锁判定）。
///
/// - 落在 [AppStorageArea.musicEmbeddedCoverTemp]（纯缓存：存储页可清，清掉下次重新提取）；
/// - 文件名 = 音频路径 + 修改时间 + 大小的哈希：改了标签就是另一张，旧的由上限淘汰；
/// - 上限：[maxEntries] 张且合计 [maxBytes]，单张超过 [maxEntryBytes] 不写；超了按最久没用的删。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/music/lyrics/visualizer/lyric_visualizer_cover.dart'
    show MusicEmbeddedCoverCache, musicCoverImageExtensionOf;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 音频文件 → 内嵌封面字节；没有为 null。
typedef MusicEmbeddedCoverReader =
    Future<Uint8List?> Function(String audioPath);

class MusicEmbeddedCoverFiles {
  MusicEmbeddedCoverFiles({
    Future<Directory> Function()? directory,
    MusicEmbeddedCoverReader? readCover,
    this.maxEntries = 64,
    this.maxBytes = 64 * 1024 * 1024,
    this.maxEntryBytes = 16 * 1024 * 1024,
    DateTime Function()? now,
  }) : _directory = directory ?? _defaultDirectory,
       _readCover = readCover ?? MusicEmbeddedCoverCache.instance.load,
       _now = now ?? DateTime.now;

  static final MusicEmbeddedCoverFiles instance = MusicEmbeddedCoverFiles();

  static Future<Directory> _defaultDirectory() async =>
      AppPaths.areaDirectory(AppStorageArea.musicEmbeddedCoverTemp);

  final Future<Directory> Function() _directory;
  final MusicEmbeddedCoverReader _readCover;
  final DateTime Function() _now;
  final int maxEntries;
  final int maxBytes;
  final int maxEntryBytes;

  /// 命中的文件多久没碰过才刷新修改时间（最久没用的先删按它排）。按天刷新而不是每次命中都
  /// 刷：iOS 侧的缩略图按源文件修改时间起名，每次都刷会让同一张图反复重缩。
  static const Duration _touchAfter = Duration(days: 1);

  /// 最近交出去的几张不淘汰：可能正显示在锁屏 / 小组件上。
  static const int _pinnedCount = 4;
  static const int _memoCapacity = 256;

  /// 音频路径 → 封面文件（null = 提取过、没有内嵌封面）。
  final Map<String, String?> _memo = <String, String?>{};
  final Map<String, Future<String?>> _inflight = <String, Future<String?>>{};
  final List<String> _pinned = <String>[];

  /// 已经提取好、文件还在的那张；还没提取 / 没有 / 被清掉了为 null（同步，进度 tick 上可调）。
  String? pathOf(String audioPath) {
    final String? path = _memo[audioPath];
    if (path == null) return null;
    if (File(path).existsSync()) return path;
    // 存储页清了缓存 / 系统回收了临时目录：当没提取过，下次重新写。
    _memo.remove(audioPath);
    return null;
  }

  /// 这个文件提取过了没有（提取过、确实没有封面也算）。
  bool isResolved(String audioPath) => _memo.containsKey(audioPath);

  /// 提取并落盘，回图片路径；没有内嵌封面 / 读不出 / 写不进回 null。同一首并发只做一次。
  Future<String?> resolve(String audioPath) =>
      _inflight[audioPath] ??= _resolve(audioPath).whenComplete(() {
        // 块体：箭头体会把 remove 回的 Future（就是自己）交给 whenComplete 去等，永远等不完。
        _inflight.remove(audioPath);
      });

  Future<String?> _resolve(String audioPath) async {
    try {
      final FileStat stat = await FileStat.stat(audioPath);
      if (stat.type == FileSystemEntityType.notFound) {
        return _remember(audioPath, null);
      }
      final Directory dir = await _directory();
      final String stem = sha1
          .convert(
            utf8.encode(
              '$audioPath|${stat.modified.millisecondsSinceEpoch}|${stat.size}',
            ),
          )
          .toString();
      final File? hit = await _existing(dir, stem);
      if (hit != null) return _remember(audioPath, hit.path);
      final Uint8List? bytes = await _readCover(audioPath);
      if (bytes == null || bytes.isEmpty || bytes.length > maxEntryBytes) {
        return _remember(audioPath, null);
      }
      await dir.create(recursive: true);
      final File target = File(
        p.join(dir.path, '$stem.${musicCoverImageExtensionOf(bytes)}'),
      );
      final File tmp = File('${target.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(target.path);
      final String? path = _remember(audioPath, target.path);
      await _trim(dir);
      return path;
    } on FileSystemException catch (e, st) {
      // 磁盘满 / 没权限：这首没有封面文件，各处画占位。记成「没有」免得每次通知都重试；
      // [resolve] 本身不看记忆，下次换到它时会再试。
      ErrorLogService.instance.log('MusicEmbeddedCoverFiles', e, st);
      return _remember(audioPath, null);
    }
  }

  Future<File?> _existing(Directory dir, String stem) async {
    for (final String ext in kMusicCoverImageExtensions) {
      final File f = File(p.join(dir.path, '$stem.$ext'));
      final FileStat stat = await f.stat();
      if (stat.type != FileSystemEntityType.file || stat.size <= 0) continue;
      if (_now().difference(stat.modified) > _touchAfter) {
        await f.setLastModified(_now());
      }
      return f;
    }
    return null;
  }

  String? _remember(String audioPath, String? file) {
    _memo.remove(audioPath);
    _memo[audioPath] = file;
    while (_memo.length > _memoCapacity) {
      _memo.remove(_memo.keys.first);
    }
    if (file != null) {
      _pinned
        ..remove(file)
        ..add(file);
      if (_pinned.length > _pinnedCount) _pinned.removeAt(0);
    }
    return file;
  }

  Future<void> _trim(Directory dir) async {
    final List<({File file, FileStat stat})> files =
        <({File file, FileStat stat})>[];
    await for (final FileSystemEntity e in dir.list()) {
      if (e is! File) continue;
      final FileStat stat = await e.stat();
      if (stat.type == FileSystemEntityType.file) {
        files.add((file: e, stat: stat));
      }
    }
    files.sort(
      (({File file, FileStat stat}) a, ({File file, FileStat stat}) b) =>
          a.stat.modified.compareTo(b.stat.modified),
    );
    int count = files.length;
    int bytes = files.fold<int>(
      0,
      (int sum, ({File file, FileStat stat}) f) => sum + f.stat.size,
    );
    final Set<String> pinned = <String>{
      for (final String path in _pinned) p.basename(path),
    };
    for (final ({File file, FileStat stat}) f in files) {
      if (count <= maxEntries && bytes <= maxBytes) return;
      final String name = p.basename(f.file.path);
      if (pinned.contains(name) || name.endsWith('.tmp')) continue;
      try {
        await f.file.delete();
      } on FileSystemException {
        // 正被别的进程读着（副屏 / 系统）：这一张留到下次。
        continue;
      }
      count--;
      bytes -= f.stat.size;
    }
  }
}

/// [musicCoverImageExtensionOf] 会给出的扩展名。
const List<String> kMusicCoverImageExtensions = <String>[
  'jpg',
  'png',
  'webp',
  'gif',
];
