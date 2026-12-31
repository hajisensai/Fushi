/// 单词音频字节的落盘缓存（「这段响应是不是音频」的判别在 fushi_engine，这里转出）。
///
/// 两个消费端：
/// - `lookup_audio_playback.dart` `webViewWordAudioUrlToPlayableRef`：弹窗交回的
///   `data:` / 词典媒体字节落盘给原生播放器；
/// - `word_audio_resolver.dart` 远端音源：Yomitan「Custom URL」型（URL 直接回
///   音频，而不是 `audioSourceList` JSON）的响应字节落盘，返回本地路径——同一次
///   请求的字节直接复用，不让播放端再打一遍（GPT-SoVITS 这类 TTS 端点会再合成
///   一遍）。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;
import 'package:fushi/src/storage/app_storage_areas.dart' show AppStorageArea;
import 'package:fushi_engine/foundation/engine_paths.dart'
    show appScratchDirectory;

export 'package:fushi_engine/dictionary/word_audio_sniff.dart';

/// 单词音频落盘缓存目录（`<专属临时根>/fushi_word_audio`）最多保留的文件数；超出按
/// mtime 淘汰最旧的。每段都是一两秒的词音频，几十个足够覆盖「反复点同一批词」。
const int kWordAudioCacheMaxFiles = 64;

/// 默认缓存目录：`<专属临时根>/fushi_word_audio`（[AppStorageArea.wordAudioTemp]）。
Directory defaultWordAudioCacheDir() =>
    appScratchDirectory(AppStorageArea.wordAudioTemp);

/// 把 [bytes] 落到 [cacheDir]（缺省 [defaultWordAudioCacheDir]）下按内容寻址的
/// `<md5>.<fileExt>` 文件并返回其路径：同一段音频复用同一文件（播放中的文件不会
/// 被下一次播放覆写），复用时刷新 mtime；目录最多留 [maxFiles] 个文件，按 mtime
/// 淘汰最旧。
Future<String> cacheWordAudioBytes(
  Uint8List bytes,
  String fileExt, {
  Directory? cacheDir,
  int maxFiles = kWordAudioCacheMaxFiles,
}) async {
  final Directory dir = cacheDir ?? defaultWordAudioCacheDir();
  await dir.create(recursive: true);
  final String name = '${md5.convert(bytes)}.$fileExt';
  final File file = File('${dir.path}${Platform.pathSeparator}$name');
  if (!await file.exists() || await file.length() != bytes.length) {
    await file.writeAsBytes(bytes, flush: true);
  } else {
    // 复用即续命：淘汰按 mtime，刚要播的这段不能被当成最旧的删掉。
    await file.setLastModified(DateTime.now());
  }
  _pruneWordAudioCache(dir, keep: file.path, maxFiles: maxFiles);
  return file.path;
}

/// 把 [dir] 收到至多 [maxFiles] 个文件：按 mtime 从旧到新删，[keep] 永不删。
/// 用 listSync（目录很小；异步 list 在 widget 测试的 fake-async 里永不完成）。
/// 单个文件删不掉（已被并发删除等）只跳过它——下一次播放会再收一次。
void _pruneWordAudioCache(
  Directory dir, {
  required String keep,
  required int maxFiles,
}) {
  final List<File> files = dir.listSync().whereType<File>().toList();
  if (files.length <= maxFiles) return;
  final List<(File, DateTime)> aged = <(File, DateTime)>[];
  for (final File f in files) {
    if (f.path == keep) continue;
    try {
      aged.add((f, f.lastModifiedSync()));
    } on FileSystemException {
      continue;
    }
  }
  aged.sort(((File, DateTime) a, (File, DateTime) b) => a.$2.compareTo(b.$2));
  final int excess = files.length - maxFiles;
  for (final (File f, DateTime _) in aged.take(excess)) {
    try {
      f.deleteSync();
    } on FileSystemException {
      continue;
    }
  }
}
