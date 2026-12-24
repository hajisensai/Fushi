import 'audiobook_model.dart';

/// 有声书播放进度的「全书毫秒」编码与 cue 的耦合（BUG-3197）。
///
/// `audiobook_progress.position_ms` 存的是**全书毫秒**：多文件有声书 = 前面各文件时长之和 +
/// 当前文件内偏移（`AudiobookPlayerController.globalPosition`）。但这里的「文件时长」
/// 不是音频的真实时长，而是**从 cue 推出来的**（该文件内 cue 的最大 `endMs`，见
/// [audiobookFileDurationsFromCues]）——`preload: false` 下开书时拿不到真实时长，
/// 历史上就一直用 cue 推。
///
/// 于是同一个毫秒数的含义随 cue 变：换一份字幕，各文件「时长」跟着变，存着的
/// 全书毫秒按新 cue 一拆就落到别的文件 / 别的偏移，用户看到的是重新导入字幕后
/// 「听书进度被重置」。真实的时间位置（第几个文件、文件内第几毫秒）与字幕无关，
/// 所以 cue 整组替换时必须按**旧 cue**把全书毫秒拆回（文件下标, 文件内偏移），
/// 再按**新 cue**重新编码——这就是 [rebaseAudiobookGlobalPositionMs]。

/// 从全书 cue 推算每个音频文件的「时长」= 该文件内 cue 的最大 `endMs`。
///
/// 播放控制器拆分 / 合成全书毫秒用的就是这一份（唯一真相源），[cues] 不必有序。
/// 没有任何 cue 时返回空列表（全书毫秒退化为文件 0 的文件内毫秒）。
List<int> audiobookFileDurationsFromCues(Iterable<AudioCue> cues) {
  final Map<int, int> maxEndByFile = <int, int>{};
  for (final AudioCue cue in cues) {
    final int held = maxEndByFile[cue.audioFileIndex] ?? cue.endMs;
    maxEndByFile[cue.audioFileIndex] = cue.endMs > held ? cue.endMs : held;
  }
  return audiobookFileDurationsFromMaxEnds(maxEndByFile);
}

/// [audiobookFileDurationsFromCues] 的聚合形态：「文件下标 → 该文件内 cue 的最大
/// `endMs`」已经由库里算好（`FushiDatabase.audioCueMaxEndByFile`）时用它，不必把整本 cue
/// 读回来。负下标不算文件；中间没有 cue 的文件时长为 0。
List<int> audiobookFileDurationsFromMaxEnds(Map<int, int> maxEndByFile) {
  int maxIdx = -1;
  for (final int idx in maxEndByFile.keys) {
    if (idx > maxIdx) maxIdx = idx;
  }
  if (maxIdx < 0) return const <int>[];
  return <int>[
    for (int i = 0; i <= maxIdx; i++)
      if (maxEndByFile[i] case final int end when end > 0) end else 0,
  ];
}

/// 全书毫秒编码用的各文件时长——播放控制器编码与仓库层换字幕时的换算**共用这一条**。
///
/// 有 cue 就按 cue 推（[audiobookFileDurationsFromCues]）；没有 cue 的流式书（只听
/// 不挂字幕）推不出时长，退回服务器给的真实音轨时长 [remoteTrackDurationsMs]。两处
/// 若各写一份，「先纯听、后补字幕」时旧编码按空列表拆、就会把进度挪到别处。
List<int> audiobookPositionDurationsMs(
  Iterable<AudioCue> cues, {
  List<int> remoteTrackDurationsMs = const <int>[],
}) => audiobookPositionDurationsOf(
  audiobookFileDurationsFromCues(cues),
  remoteTrackDurationsMs: remoteTrackDurationsMs,
);

/// [audiobookPositionDurationsMs]，cue 推出的各文件时长 [fromCues] 已经算好时用。
List<int> audiobookPositionDurationsOf(
  List<int> fromCues, {
  List<int> remoteTrackDurationsMs = const <int>[],
}) => fromCues.isEmpty && remoteTrackDurationsMs.isNotEmpty
    ? remoteTrackDurationsMs
    : fromCues;

/// 把按 [oldDurationsMs] 编码的全书毫秒 [globalMs] 换算成按 [newDurationsMs]
/// 编码的全书毫秒，保持（文件下标, 文件内偏移）这一**真实时间位置**不变。
///
/// 拆分口径与 `AudiobookPlayerController.splitGlobalMs` 相同（逐文件减，最后一个
/// 文件吃掉余数），但**不钳制**最后一个文件内的偏移：cue 推出的时长通常短于真实
/// 音频（片尾没有 cue），钳了就会把片尾的位置拽回最后一句。合成口径与
/// `globalPosition` 相同（下标越过新时长表时，基数取到表尾为止）。
int rebaseAudiobookGlobalPositionMs(
  int globalMs,
  List<int> oldDurationsMs,
  List<int> newDurationsMs,
) {
  if (globalMs <= 0) return globalMs;
  int remaining = globalMs;
  int fileIndex = 0;
  for (; fileIndex < oldDurationsMs.length - 1; fileIndex++) {
    final int d = oldDurationsMs[fileIndex];
    if (remaining < d) break;
    remaining -= d;
  }
  int base = 0;
  for (int i = 0; i < fileIndex && i < newDurationsMs.length; i++) {
    base += newDurationsMs[i];
  }
  return base + remaining;
}

/// 文件结构不变、只按下标换掉了 [swapped] 这几个文件的内容（漫画有声换某几句的音频：
/// 文件数与顺序不变，每个下标仍是同一句）、cue 时长从 [oldDurationsMs] 变成
/// [newDurationsMs] 之后，全书毫秒 [globalMs] 该落在哪。
///
/// 按旧时长拆成（文件下标, 文件内偏移）：断点所在文件没换 → 下标与偏移都不变，按新
/// 时长重新编码（同 [rebaseAudiobookGlobalPositionMs]）；换了 → 落到这个文件的开头
/// ——旧音频里的偏移对新音频没有意义，从这一句开头接着听。**不**像
/// [audiobookPositionSurvivesAudioChange] 那样因为断点之前有文件变了就归零：那条判据
/// 针对「换了一套音频」，这里每个下标还是同一句，用户听到哪一句没变。
int audiobookPositionAfterFilesSwapped(
  int globalMs,
  List<int> oldDurationsMs,
  List<int> newDurationsMs,
  Set<int> swapped,
) {
  if (globalMs <= 0) return globalMs;
  int remaining = globalMs;
  int fileIndex = 0;
  for (; fileIndex < oldDurationsMs.length - 1; fileIndex++) {
    final int d = oldDurationsMs[fileIndex];
    if (remaining < d) break;
    remaining -= d;
  }
  int base = 0;
  for (int i = 0; i < fileIndex && i < newDurationsMs.length; i++) {
    base += newDurationsMs[i];
  }
  return swapped.contains(fileIndex) ? base : base + remaining;
}

/// 音频列表从 [oldPaths] 换成 [newPaths] 之后，存着的全书毫秒 [globalMs] 是否还指向
/// **同一段声音**（BUG-1679 的精确判据）。
///
/// 全书毫秒按 [durationsMs]（[audiobookPositionDurationsMs]，与 cue 绑定、与音频列表
/// 无关）拆成（文件下标, 文件内偏移），拆分口径与 [rebaseAudiobookGlobalPositionMs]
/// 相同。换音频不换 cue 时编码不变，所以只要**这个文件以及它之前的每个文件**在新
/// 列表里同一下标上还是同一个文件，同一个数字就仍落在同一处——章节追加在后面、
/// 断点之后插入 / 删掉的分段都不该把「听到哪儿了」清零。前面任何一个文件变了
/// （换了一套音频、断点之前插进 / 删掉一段），同一个数字就指向别的声音，必须归零。
///
/// [globalMs] ≤ 0（没听过）恒为 true：没有可丢的进度。
bool audiobookPositionSurvivesAudioChange({
  required int globalMs,
  required List<int> durationsMs,
  required List<String> oldPaths,
  required List<String> newPaths,
}) {
  if (globalMs <= 0) return true;
  int remaining = globalMs;
  int fileIndex = 0;
  for (; fileIndex < durationsMs.length - 1; fileIndex++) {
    final int d = durationsMs[fileIndex];
    if (remaining < d) break;
    remaining -= d;
  }
  if (fileIndex >= oldPaths.length || fileIndex >= newPaths.length) {
    return false;
  }
  for (int i = 0; i <= fileIndex; i++) {
    if (oldPaths[i] != newPaths[i]) return false;
  }
  return true;
}
