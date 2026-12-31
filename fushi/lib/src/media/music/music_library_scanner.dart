/// 音乐来源库扫描器已迁入引擎（#5551）；这里保留 app 侧扫描完成回调装配点并转出引擎实现。
library;

import 'dart:io';

import 'package:fushi_engine/media/music/music_library_scanner.dart' as engine;

import 'package:fushi/src/storage/app_paths.dart';

export 'package:fushi_engine/media/music/music_library_scanner.dart'
    hide MusicLibraryScanner;

/// 音乐来源扫描完一次后的装配点（AppModel 接到后台响度扫描，设计 §7.3）。
void Function()? onMusicSourceScanned;

/// app 侧默认封面缓存目录装配（行为与引擎实现完全一致，未调 `installEngine` 的 app 单测
/// 也能走 [AppPaths.musicCoversDirectory]）。
class MusicLibraryScanner extends engine.MusicLibraryScanner {
  MusicLibraryScanner(
    super.db, {
    super.scanner,
    super.discRegistrar,
    super.listingScanner,
    Future<Directory> Function()? coverDirectory,
    super.playlistParser,
    super.parserRevision,
  }) : super(coverDirectory: coverDirectory ?? AppPaths.musicCoversDirectory);
}
