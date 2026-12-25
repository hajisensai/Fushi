/// 合成音频的磁盘缓存。
///
/// - 键 = sha256(音色身份 + 合成文本)，文件名只用散列（不把正文写进路径）。
/// - 引擎先写 `<key>.part`，校验容器与时长后原子改名发布成 `<key>.<真实格式>`
///   （`.wav` / `.mp3`），旁边写 `<key>.json`（格式 / 时长 / 词边界）。坏文件不发布。
/// - 正在被播放器用的键 [pin] 住，淘汰（按最近使用时间）跳过它们。
///
/// 全应用只应有一个实例（pin 计数不跨实例共享）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/foundation/engine_notifier.dart';
import 'package:fushi_engine/storage/storage_tree_walk.dart';
import 'package:fushi_engine/tts/tts_audio_probe.dart';
import 'package:fushi_engine/tts/tts_types.dart';

class TtsCachedAudio {
  const TtsCachedAudio({
    required this.key,
    required this.path,
    required this.format,
    required this.durationMs,
    this.boundaries = const <TtsBoundary>[],
  });

  final String key;
  final String path;
  final TtsAudioFormat format;
  final int durationMs;
  final List<TtsBoundary> boundaries;
}

/// 朗读合成音频缓存。[hasPins] 变化（第一句被钉住 / 最后一句被放开）时通知监听者：
/// 存储页据此刷新「此刻能不能清缓存」。
class TtsAudioCache extends EngineChangeNotifier {
  TtsAudioCache({required this.root, this.maxBytes = 512 * 1024 * 1024});

  final Directory root;
  final int maxBytes;

  /// 批量合成临时目录的父目录（在 [root] 下，成品改名发布不跨卷）。
  static const String batchScratchDirName = '.irodori_batch';

  final Map<String, int> _pins = <String, int>{};

  /// 本进程正在用的批量临时目录；[batchScratchDirName] 下不在这里的都是上次异常
  /// 退出 / 删除失败留下的。
  final Set<String> _batchScratch = <String>{};
  Future<void> _tail = Future<void>.value();

  static String keyFor(Map<String, Object?> audioIdentity, String text) {
    final List<String> names = audioIdentity.keys.toList()..sort();
    final String canonical = jsonEncode(<String, Object?>{
      'v': 1,
      'identity': <String, Object?>{
        for (final String n in names) n: audioIdentity[n],
      },
      'text': text,
    });
    return sha256.convert(utf8.encode(canonical)).toString();
  }

  void pin(String key) {
    final bool before = hasPins;
    _pins[key] = (_pins[key] ?? 0) + 1;
    if (!before) notifyListeners();
  }

  void unpin(String key) {
    final bool before = hasPins;
    final int count = (_pins[key] ?? 0) - 1;
    if (count <= 0) {
      _pins.remove(key);
    } else {
      _pins[key] = count;
    }
    if (before && !hasPins) notifyListeners();
  }

  bool isPinned(String key) => _pins.containsKey(key);

  /// 此刻有没有句子被钉着（存储页据此决定现在能不能清缓存）。
  bool get hasPins => _pins.isNotEmpty;

  File _meta(String key) => File(p.join(root.path, '$key.json'));

  /// 已发布音频的文件，名字带真实容器的扩展名。Apple 的 AVPlayer（just_audio 在
  /// iOS / macOS 上的后端）打开本地文件先看扩展名，不认识的一律「Cannot Open」
  /// （-11828），不管内容是什么——所以不能用与格式无关的统一名字（BUG-6472）。
  File _audio(String key, TtsAudioFormat format) =>
      File(p.join(root.path, '$key.${format.extension}'));

  /// 旧版缓存的音频一律叫 `<key>.audio`，命中时改成真名（[_publishedAudio]）：那是
  /// 花过额度合成的，不能因为换了命名就作废。
  File _legacyAudio(String key) => File(p.join(root.path, '$key.audio'));

  /// 这个键名下可能存在的全部音频文件（两种容器 + 旧名字）。
  List<File> _audioCandidates(String key) => <File>[
    for (final TtsAudioFormat format in TtsAudioFormat.values)
      _audio(key, format),
    _legacyAudio(key),
  ];

  /// 这一句音频**此刻**的路径。容器格式合成完才知道、文件名跟着它走，所以要用时
  /// 现取，不能在合成之前取了存着；还没合成时给出的路径上没有文件。
  String audioPathFor(String key) {
    final List<File> candidates = _audioCandidates(key);
    return candidates
        .firstWhere((File f) => f.existsSync(), orElse: () => candidates.first)
        .path;
  }

  /// 已发布条目的音频文件（可能不存在）；旧名字的在这里改成真名。
  Future<File> _publishedAudio(String key, TtsAudioFormat format) async {
    final File audio = _audio(key, format);
    if (await audio.exists()) return audio;
    final File legacy = _legacyAudio(key);
    if (!await legacy.exists()) return audio;
    try {
      return await legacy.rename(audio.path);
    } on FileSystemException {
      // 同键的另一路 lookup 刚改完名 → 真名已在；旧文件一时被别的进程占着（Windows
      // 上改不了名）→ 这次照旧用旧名字，下次命中再改，不重新合成。
      return await legacy.exists() ? legacy : audio;
    }
  }

  /// 已发布的缓存；元数据或音频缺失 / 不一致时返回 null（调用方重合成）。
  Future<TtsCachedAudio?> lookup(String key) async {
    final File meta = _meta(key);
    if (!await meta.exists()) return null;
    try {
      final Object? raw = jsonDecode(await meta.readAsString());
      if (raw is! Map) return null;
      final Object? formatName = raw['format'];
      final TtsAudioFormat? format = TtsAudioFormat.parse(
        formatName is String ? formatName : null,
      );
      final Object? duration = raw['durationMs'];
      final Object? size = raw['bytes'];
      if (format == null || duration is! int || size is! int) return null;
      final File audio = await _publishedAudio(key, format);
      if (!await audio.exists() || await audio.length() != size) return null;
      // 最近使用时间 = 元数据 mtime，淘汰按它排。
      unawaited(meta.setLastModified(DateTime.now()).catchError((Object _) {}));
      final Object? rawBoundaries = raw['boundaries'];
      return TtsCachedAudio(
        key: key,
        path: audio.path,
        format: format,
        durationMs: duration,
        boundaries: <TtsBoundary>[
          if (rawBoundaries is List)
            for (final Object? b in rawBoundaries)
              if (TtsBoundary.fromJson(b) case final TtsBoundary boundary)
                boundary,
        ],
      );
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// 命中直接返回；否则调用 [synthesize] 写临时文件，校验后发布。
  Future<TtsCachedAudio> obtain(
    String key,
    Future<TtsResult> Function(String outputPath) synthesize,
  ) async {
    final TtsCachedAudio? hit = await lookup(key);
    if (hit != null) return hit;
    await root.create(recursive: true);
    final File part = File(
      p.join(root.path, '$key.${DateTime.now().microsecondsSinceEpoch}.part'),
    );
    try {
      final TtsResult result = await synthesize(part.path);
      final Uint8List bytes = await part.readAsBytes();
      final TtsAudioFormat? format = sniffTtsAudioFormat(bytes);
      final int? durationMs = format == null
          ? null
          : probeTtsAudioDurationMs(bytes, format);
      if (format == null || durationMs == null || durationMs <= 0) {
        throw const TtsFailure(TtsFailureCode.badResponse, 'invalid audio');
      }
      return await _serialized(() async {
        // 同 key 的另一路合成（书里相邻的重复短句「はい」「……」在并发 >1 时
        // 同时在途）可能已经先发布了：直接复用它，不删不覆盖——那个文件可能已
        // 被播放器打开，Windows 上删除正被打开的文件会抛 FileSystemException，
        // 让调度器把整条朗读判失败停下。本次的 .part 由 finally 清掉。
        final TtsCachedAudio? published = await lookup(key);
        if (published != null) return published;
        // 走到这里说明没有可用的已发布条目：同键的残留（含另一种容器的）先删掉，
        // 一个键只留一份音频。
        for (final File stale in _audioCandidates(key)) {
          if (await stale.exists()) await stale.delete();
        }
        final File audio = _audio(key, format);
        await part.rename(audio.path);
        final File meta = _meta(key);
        final File metaPart = File('${meta.path}.part');
        await metaPart.writeAsString(
          jsonEncode(<String, Object?>{
            'format': format.extension,
            'durationMs': durationMs,
            'bytes': bytes.length,
            'boundaries': <Object?>[
              for (final TtsBoundary b in result.boundaries) b.toJson(),
            ],
          }),
        );
        await metaPart.rename(meta.path);
        await _evictLocked(protect: key);
        return TtsCachedAudio(
          key: key,
          path: audio.path,
          format: format,
          durationMs: durationMs,
          boundaries: result.boundaries,
        );
      });
    } finally {
      if (await part.exists()) {
        try {
          await part.delete();
        } on FileSystemException {
          // 下次启动的淘汰会扫掉残留 .part。
        }
      }
    }
  }

  /// 开一个批量合成的临时目录（小说窗口、漫画整卷共用）。里面的文件还没按缓存键
  /// 发布，淘汰与 [clear] 都不碰；用完必须 [releaseBatchScratch]。目录名唯一，可以
  /// 直接当批处理任务的 id。
  Future<Directory> createBatchScratch() => _serialized(() async {
    await _sweepBatchScratch();
    final Directory parent = Directory(p.join(root.path, batchScratchDirName));
    await parent.create(recursive: true);
    final Directory scratch = await parent.createTemp('batch-');
    _batchScratch.add(p.basename(scratch.path));
    return scratch;
  });

  /// 归还 [createBatchScratch] 开的目录。删不掉（Windows 上文件仍被占用）不影响已
  /// 合成的句子，留给下一次清理。
  Future<void> releaseBatchScratch(Directory scratch) => _serialized(() async {
    _batchScratch.remove(p.basename(scratch.path));
    await _sweepBatchScratch();
  });

  /// 删掉没有任务在用的批量临时目录。只在 [_serialized] 里调。
  Future<void> _sweepBatchScratch() async {
    final Directory parent = Directory(p.join(root.path, batchScratchDirName));
    if (!await parent.exists()) return;
    await for (final FileSystemEntity e in parent.list(followLinks: false)) {
      if (_batchScratch.contains(p.basename(e.path))) continue;
      try {
        await e.delete(recursive: true);
      } on FileSystemException {
        // 被占用的留到下次清理。
      }
    }
  }

  Future<T> _serialized<T>(Future<T> Function() op) {
    final Completer<T> done = Completer<T>();
    _tail = _tail.then((_) async {
      try {
        done.complete(await op());
      } catch (e, s) {
        done.completeError(e, s);
      }
    });
    return done.future;
  }

  /// 丢弃一句的缓存（「重新生成」）。正在被使用的不删，返回 false。
  Future<bool> remove(String key) => _serialized(() async {
    if (isPinned(key)) return false;
    for (final File f in <File>[_meta(key), ..._audioCandidates(key)]) {
      if (await f.exists()) await f.delete();
    }
    return true;
  });

  /// 总占用（字节）：经唯一的占用遍历量（与存储页同一个口径，后台 isolate 里走）。
  Future<int> sizeBytes() => measureTreeBytes(root.path);

  /// 清空未被使用的缓存（含上次异常退出留下的批量临时目录）。
  Future<void> clear() => _serialized(() async {
    if (!await root.exists()) return;
    await _sweepBatchScratch();
    await for (final FileSystemEntity e in root.list()) {
      if (e is! File) continue;
      final String name = p.basename(e.path);
      if (name.endsWith('.part')) continue;
      final String key = name.split('.').first;
      if (isPinned(key)) continue;
      try {
        await e.delete();
      } on FileSystemException {
        // 被占用的文件留到下次。
      }
    }
  });

  Future<void> _evictLocked({required String protect}) async {
    final Map<String, List<StorageFileEntry>> byKey =
        <String, List<StorageFileEntry>>{};
    final Map<String, DateTime> usedAt = <String, DateTime>{};
    int total = 0;
    // 逐个文件的大小与时刻经唯一的占用遍历取（后台 isolate），不在这里另列目录量一遍。
    for (final StorageFileEntry e in await measureTreeFiles(root.path)) {
      // 只有根下的音频与元数据是已发布条目。子目录是制作中的小说 / 漫画批次
      // （[createBatchScratch]）与漫画旁白参考音频，都不按缓存键管理。
      if (!p.equals(p.dirname(e.path), root.path)) continue;
      final String name = p.basename(e.path);
      // 在写的临时文件属于正在进行的合成，不参与淘汰。
      if (name.endsWith('.part')) continue;
      final String key = name.split('.').first;
      total += e.bytes;
      byKey.putIfAbsent(key, () => <StorageFileEntry>[]).add(e);
      if (name.endsWith('.json')) usedAt[key] = e.modified;
      usedAt.putIfAbsent(key, () => e.modified);
    }
    if (total <= maxBytes) return;
    final List<String> order = byKey.keys.toList()
      ..sort((String a, String b) => usedAt[a]!.compareTo(usedAt[b]!));
    for (final String key in order) {
      if (total <= maxBytes) break;
      if (key == protect || isPinned(key)) continue;
      for (final StorageFileEntry e in byKey[key]!) {
        try {
          await File(e.path).delete();
          total -= e.bytes;
        } on FileSystemException {
          // Windows 上播放器仍持有的文件删不掉：跳过，下次再试。
        }
      }
    }
  }
}
