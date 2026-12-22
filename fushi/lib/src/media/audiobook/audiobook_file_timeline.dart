/// 多文件有声书的全书时间轴：各音频文件的时长与起点（毫秒）。
///
/// 起点是时长的前缀和，建表时一次算好；「某文件之前累计多长」是查表，不再每次从第 0
/// 个文件加起——TTS 朗读每句一个音频文件，文件数就是句数，逐条 cue 各累加一遍是平方级
/// （BUG-6295）。时长换了就换一个新实例，起点不可能与时长脱节。
class AudiobookFileTimeline {
  factory AudiobookFileTimeline(List<int> durationsMs) {
    final List<int> startsMs = <int>[0];
    int start = 0;
    for (final int duration in durationsMs) {
      start += duration;
      startsMs.add(start);
    }
    return AudiobookFileTimeline._(durationsMs, startsMs);
  }

  const AudiobookFileTimeline._(this.durationsMs, this._startsMs);

  /// 没有文件时长（单文件 / 无对齐 / 未就绪）。
  static const AudiobookFileTimeline empty = AudiobookFileTimeline._(
    <int>[],
    <int>[0],
  );

  /// 每个文件的时长，下标 = audioFileIndex。
  final List<int> durationsMs;

  /// `_startsMs[i]` = 第 i 个文件的起点；比 [durationsMs] 多一项，末项是时长总和。
  final List<int> _startsMs;

  bool get isEmpty => durationsMs.isEmpty;
  bool get isNotEmpty => durationsMs.isNotEmpty;

  /// 第 [fileIndex] 个文件之前所有文件的时长之和。下标越过表尾取总和，负数取 0。
  int startOfFile(int fileIndex) =>
      _startsMs[fileIndex.clamp(0, _startsMs.length - 1)];
}
