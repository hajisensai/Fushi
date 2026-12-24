/// 播放会话装载有声书 / 字幕书音频时的文件解析——**只服务「要读哪些文件」**。
///
/// 多文件有声书的播放顺序是**位置**：`AudioCue.audioFileIndex` 指向登记列表里的
/// 下标。所以解析结果是按下标排的槽位（[AudiobookPlaybackFiles.slots]），每个槽位
/// 自己说在不在盘上——缺一个文件绝不能让后面的文件挪到前一个下标上（BUG-6019：
/// 以前只返回「还在的文件」，中间缺一个，后面每个文件的 cue 都播到别的文件上）。
///
/// 只认存下来的 `audioPaths`。只有 `audioRoot`、没有文件列表的旧「目录模式」行由
/// [materializeLegacyAudioRoots] 落表（启动时 / 书架体检时）；还没落成表的（目录
/// 不在，所以本来也没有文件可播）按「本机没有音频」处理——读的时候不再现扫目录，
/// 否则那个目录里加一个、删一个文件，整本书的顺序就悄悄挪位。
///
/// **这个口径也不是删除判据。** 删除走 `audiobook_local_files.dart` 的
/// [audiobookLocalFilePaths]：带 `audioRoot` 标记的行（列表来自目录扫描）一个都不删。
library;

import 'dart:io';

import 'audiobook_local_files.dart' show audiobookLocalFilePaths;
import 'legacy_audio_root_repair.dart' show materializeLegacyAudioRoots;

/// 一个登记的音频文件在播放顺序里的位置：[path] 是登记路径在本机的视图（本机解析
/// 不了的登记是空串，见 `RootRegistry.localPathsOrEmpty`），[present] 是解析那一刻它
/// 在不在盘上（空串恒为 false）。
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

/// 登记的文件里至少有一个在盘上（= [resolveAudiobookPlaybackFiles] 结果的
/// [AudiobookPlaybackFiles.hasLocalAudio]），找到第一个就停，不逐个探完。
Future<bool> hasLocalPlaybackAudio(List<String>? audioPaths) async {
  for (final String path in audioPaths ?? const <String>[]) {
    if (path.isNotEmpty && await File(path).exists()) return true;
  }
  return false;
}

/// 播放装载用的音频槽位：逐个登记路径探一次盘、保持下标。没登记（含还没落表的
/// 旧目录模式行）= [AudiobookPlaybackFiles.none]。
Future<AudiobookPlaybackFiles> resolveAudiobookPlaybackFiles({
  required List<String>? audioPaths,
}) async {
  if (audioPaths == null || audioPaths.isEmpty) {
    return AudiobookPlaybackFiles.none;
  }
  final List<AudiobookFileSlot> slots = <AudiobookFileSlot>[];
  for (final String path in audioPaths) {
    slots.add(
      AudiobookFileSlot(
        path: path,
        present: path.isNotEmpty && await File(path).exists(),
      ),
    );
  }
  return AudiobookPlaybackFiles(slots);
}
