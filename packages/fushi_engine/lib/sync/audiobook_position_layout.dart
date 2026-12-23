/// 有声书断点（全书毫秒）在两台设备之间能不能原样交换（BUG-6374）。
///
/// 断点按「各文件时长之和 + 文件内偏移」编码，时长由**各自库里的 cue** 推出
/// （`audiobookFileDurationsFromCues`）。两端字幕不同（host 换了字幕、本机这份推迟到下一轮
/// 才拉；或处在冲突里等用户选）时，同一个数字在两端指向不同的地方。host 清单把自己的时长
/// 表一起带上（`RemoteAudiobookInfo.fileDurationsMs`），client 据此判这一对断点会不会被读错
/// （[audiobookPositionsInterchangeable]）；会读错就等内容对齐后再同步。
library;

import 'package:fushi_audio/fushi_audio_core.dart'
    show AudioCue, audiobookFileDurationsFromCues;
import 'package:fushi_core/fushi_core.dart';

/// 每个库各一份缓存：cue 命名空间 → （算它时的 cue 代次, 结果）。
final Expando<Map<String, (String, List<int>)>> _cache =
    Expando<Map<String, (String, List<int>)>>('audiobookFileDurations');

/// 命名空间 [cueKey]（有声书身份的 progress key）的断点编码用的各文件时长。cue 没换过
/// （[FushiDatabase.cueGenerationOf]）就用缓存。
Future<List<int>> audiobookStoredFileDurations(
  FushiDatabase db,
  String cueKey,
) async {
  final Map<String, (String, List<int>)> byKey = _cache[db] ??=
      <String, (String, List<int>)>{};
  final String generation = await db.cueGenerationOf(cueKey);
  final (String, List<int>)? hit = byKey[cueKey];
  if (hit != null && hit.$1 == generation) return hit.$2;
  final List<int> durations = List<int>.unmodifiable(
    audiobookFileDurationsFromCues(
      (await db.getCuesForBook(cueKey)).map(AudioCue.fromRow),
    ),
  );
  byKey[cueKey] = (generation, durations);
  return durations;
}

/// 本机断点 [localMs]（按 [localDurationsMs] 编码）与对端断点 [remoteMs]（按
/// [remoteDurationsMs] 编码）交换之后，两端是否都仍读成原来的（文件, 文件内偏移）。
bool audiobookPositionsInterchangeable({
  required int localMs,
  required List<int> localDurationsMs,
  required int remoteMs,
  required List<int> remoteDurationsMs,
}) => <int>[localMs, remoteMs].every(
  (int ms) => _split(ms, localDurationsMs) == _split(ms, remoteDurationsMs),
);

/// 全书毫秒拆成（文件下标, 文件内偏移），口径同 `rebaseAudiobookGlobalPositionMs`：逐文件
/// 减，最后一个文件吃掉余数。
(int, int) _split(int globalMs, List<int> durationsMs) {
  int remaining = globalMs;
  int file = 0;
  for (; file < durationsMs.length - 1; file++) {
    if (remaining < durationsMs[file]) break;
    remaining -= durationsMs[file];
  }
  return (file, remaining);
}
