/// 播放会话装载有声书 / 字幕书音频时的文件解析——**只服务「要读哪些文件」**。
///
/// 多文件有声书的播放顺序是**位置**：`AudioCue.audioFileIndex` 指向登记列表里的
/// 下标。所以解析结果是按下标排的槽位（[AudiobookPlaybackFiles.slots]），每个槽位
/// 自己说在不在盘上——缺一个文件绝不能让后面的文件挪到前一个下标上（BUG-5842：
/// 以前只返回「还在的文件」，中间缺一个，后面每个文件的 cue 都播到别的文件上）。
///
/// `audioPaths` 没登记、只有 `audioRoot` 的旧「目录模式」行：枚举目录里的音频文件
/// 按名排序（[enumerateLegacyAudioRoot]，全仓唯一一份），读的口径故意宽松，多认出
/// 一个文件顶多多一条轨。
///
/// **这个口径绝不能拿去当删除判据。** 删除走
/// `audiobook_local_files.dart` 的 [audiobookLocalFilePaths]，那里只认显式登记
/// 的路径——「这个目录里有什么」不等于「这条记录拥有什么」。
library;

import 'dart:io';

import 'audio_file_sort.dart';
import 'audiobook_storage.dart';

/// 一个登记的音频文件在播放顺序里的位置：[path] 是登记的路径，[present] 是解析
/// 那一刻它在不在盘上。
final class AudiobookFileSlot {
  const AudiobookFileSlot({required this.path, required this.present});

  final String path;
  final bool present;

  File get file => File(path);
}

/// 一本书登记的全部音频文件，**下标 = `AudioCue.audioFileIndex`**。
///
/// 没有「只给还在的文件」的列表形态：那正是会错位的形态。要整本播放 / 导出就拿
/// [completeFiles]（缺任何一个都是 null）；按 cue 取单个文件拿 [fileAt]（缺的那个
/// 是 null，其余照常）；只问「本机有没有音频」拿 [hasLocalAudio]。
final class AudiobookPlaybackFiles {
  AudiobookPlaybackFiles(Iterable<AudiobookFileSlot> slots)
    : slots = List<AudiobookFileSlot>.unmodifiable(slots);

  static final AudiobookPlaybackFiles none = AudiobookPlaybackFiles(
    const <AudiobookFileSlot>[],
  );

  final List<AudiobookFileSlot> slots;

  /// 登记的文件数（含缺失的）。
  int get length => slots.length;

  bool get isEmpty => slots.isEmpty;

  /// 登记顺序的全部路径（含缺失的），下标与 cue 一致。
  List<String> get paths => <String>[
    for (final AudiobookFileSlot s in slots) s.path,
  ];

  /// 本机至少有一个登记的文件——「这本书的音频在本机」的判据（没有时才考虑远端
  /// 流式绑定）。
  bool get hasLocalAudio => slots.any((AudiobookFileSlot s) => s.present);

  /// 至少登记了一个文件，且全部在盘上。
  bool get isComplete =>
      slots.isNotEmpty && slots.every((AudiobookFileSlot s) => s.present);

  /// 缺失槽位的下标（升序）。
  List<int> get missingIndices => <int>[
    for (int i = 0; i < slots.length; i++)
      if (!slots[i].present) i,
  ];

  /// 可以整本播放 / 导出的文件列表：[isComplete] 时按下标给出全部文件，否则 null。
  List<File>? get completeFiles => isComplete
      ? <File>[for (final AudiobookFileSlot s in slots) s.file]
      : null;

  /// `audioFileIndex` 对应的文件；越界或该文件不在盘上时为 null。
  File? fileAt(int audioFileIndex) {
    if (audioFileIndex < 0 || audioFileIndex >= slots.length) return null;
    final AudiobookFileSlot slot = slots[audioFileIndex];
    return slot.present ? slot.file : null;
  }
}

/// 播放装载用的音频槽位：[audioPaths] 非空时逐个登记路径探一次盘、保持下标；否则
/// 是旧目录模式行，枚举 [audioRoot]（[enumerateLegacyAudioRoot]，枚举出来的都在）。
Future<AudiobookPlaybackFiles> resolveAudiobookPlaybackFiles({
  required List<String>? audioPaths,
  required String? audioRoot,
}) async {
  if (audioPaths != null && audioPaths.isNotEmpty) {
    final List<AudiobookFileSlot> slots = <AudiobookFileSlot>[];
    for (final String path in audioPaths) {
      slots.add(
        AudiobookFileSlot(path: path, present: await File(path).exists()),
      );
    }
    return AudiobookPlaybackFiles(slots);
  }
  final List<String>? enumerated = audioRoot == null
      ? null
      : await enumerateLegacyAudioRoot(audioRoot);
  if (enumerated == null) return AudiobookPlaybackFiles.none;
  return AudiobookPlaybackFiles(<AudiobookFileSlot>[
    for (final String path in enumerated)
      AudiobookFileSlot(path: path, present: true),
  ]);
}

/// 旧「目录模式」行（只存了 `audioRoot`、没有 `audioPathsJson`）的音频清单：
/// [audioRoot] 的直接子音频文件（不递归、只收 [AudiobookStorage.isAudioFile]），
/// 按 [compareAudioFilePath] 排序——这个顺序的下标就是这类行的 `audioFileIndex`。
///
/// 全仓唯一一份目录模式枚举：播放、同步打包 / 内容版本、批量制卡都经这里，
/// 不许各抄一份（只要有一份排序不同，同一本书在不同入口就是不同的顺序）。
///
/// 返回 null = [audioRoot] 为空串或目录不存在；目录在但一个音频都没有时返回空表。
Future<List<String>?> enumerateLegacyAudioRoot(String audioRoot) async {
  if (audioRoot.trim().isEmpty) return null;
  final Directory dir = Directory(audioRoot);
  if (!await dir.exists()) return null;
  final List<String> found = <String>[];
  await for (final FileSystemEntity entity in dir.list()) {
    if (entity is File && AudiobookStorage.isAudioFile(entity.path)) {
      found.add(entity.path);
    }
  }
  return found..sort(compareAudioFilePath);
}
