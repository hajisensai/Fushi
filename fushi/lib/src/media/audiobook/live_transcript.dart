import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_asr_core/asr_core.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart' show computeWithRoots;
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:path/path.dart' as p;

/// 每次 run 独立。进度只唤醒已打开的跟读窗口，后台任务不重复解析整本书。
class LiveTranscript extends ChangeNotifier {
  LiveTranscript(this.paths, this.readBatch);

  factory LiveTranscript.local(
    List<String> paths,
    AsrTranscriptionService service,
    AsrLanguage language,
  ) => LiveTranscript(paths, (int offset) async {
    final Directory dir = await service.jobDirFor(paths, language);
    return readTranscriptBatch(
      File(p.join(dir.path, AsrJobFiles.segments)),
      offset,
    );
  });

  static final Expando<LiveTranscript> jobs = Expando<LiveTranscript>();
  final List<String> paths;
  final Future<TranscriptBatch> Function(int offset) readBatch;
  int count = 0;
  AsrTranscribeResult? result;
  bool stopped = false;

  void update(int segments) {
    if (segments <= count || stopped || result != null) return;
    count = segments;
    notifyListeners();
  }

  void finish(AsrTranscribeResult value) {
    result = value;
    notifyListeners();
  }

  void stop() {
    if (result != null || stopped) return;
    stopped = true;
    notifyListeners();
  }

  static LiveTranscript? forJob(AudiobookTranscribeJob job) =>
      job.status == AudiobookTranscribeJobStatus.running ? jobs[job] : null;
}

typedef TranscriptBatch = ({int offset, List<AsrCue> cues});

/// 不跨文件合并局部时间轴。识别器可能按长度组批，返回顺序并非时间顺序。
List<AsrCue> localTranscriptCues(List<AsrTranscribedSegment> segments) {
  final Map<int, List<AsrTranscribedSegment>> files =
      <int, List<AsrTranscribedSegment>>{};
  for (final AsrTranscribedSegment s in segments) {
    (files[s.audioFileIndex] ??= <AsrTranscribedSegment>[]).add(s);
  }
  return <AsrCue>[
    for (final List<AsrTranscribedSegment> file in files.values)
      ...const AsrCueBuilder().build(file),
  ];
}

/// 只消费完整的 JSONL 行。后端可能正在追加下一批，末尾甚至可能截在 UTF-8 字符中间。
Future<TranscriptBatch> readTranscriptBatch(File file, int offset) async {
  final RandomAccessFile input = await file.open();
  final Uint8List bytes;
  try {
    await input.setPosition(offset);
    bytes = await input.read((await input.length()) - offset);
  } finally {
    await input.close();
  }
  final int length = bytes.lastIndexOf(10) + 1;
  if (length == 0) return (offset: offset, cues: <AsrCue>[]);
  final List<AsrCue> cues = await computeWithRoots<Uint8List, List<AsrCue>>(
    _decode,
    Uint8List.sublistView(bytes, 0, length),
  );
  return (offset: offset + length, cues: cues);
}

List<AsrCue> _decode(
  Uint8List bytes,
) => localTranscriptCues(<AsrTranscribedSegment>[
  for (final String line in const LineSplitter().convert(utf8.decode(bytes)))
    if (line.isNotEmpty)
      AsrTranscribedSegment.fromJson(jsonDecode(line) as Map<String, Object?>),
]);

Future<List<AsrCue>> finalTranscript(AsrTranscribeResult result) async {
  final List<AudioCue> cues = await SrtParser.parse(
    srtFile: File(result.srtPath),
    bookKey: result.srtPath,
  );
  reindexCuesByFileBoundaries(
    cues: cues,
    fileDurationsMs: result.fileDurationsMs,
  );
  return <AsrCue>[
    for (final AudioCue c in cues)
      AsrCue(
        startMs: c.startMs,
        endMs: c.endMs,
        text: c.text,
        audioFileIndex: c.audioFileIndex,
      ),
  ];
}

int _compare(AsrCue a, AsrCue b) {
  final int file = a.audioFileIndex.compareTo(b.audioFileIndex);
  return file != 0 ? file : a.startMs.compareTo(b.startMs);
}

/// 开始时刻不晚于 [file] 内 [ms] 的句子条数，也是同一时刻的新句子该插入的下标。
int _countUntil(List<AsrCue> cues, int file, int ms) {
  int low = 0;
  int high = cues.length;
  while (low < high) {
    final int mid = (low + high) ~/ 2;
    final AsrCue c = cues[mid];
    if (c.audioFileIndex < file ||
        (c.audioFileIndex == file && c.startMs <= ms)) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return low;
}

/// [file] 内 [ms] 所在、或在它之前最近的一句的下标；早于首句或空稿时是 0。
int transcriptIndexAt(List<AsrCue> cues, int file, int ms) {
  final int count = _countUntil(cues, file, ms);
  return count == 0 ? 0 : count - 1;
}

/// 已打开窗口的游标。重开时从头读取断点，绝不复用另一次 run 的字节偏移。
class TranscriptCursor {
  int _offset = 0;

  /// 按时间排好的稿子。来了新批次或换稿时整份换新，不就地改：列表要拿旧稿对照
  /// 屏幕上的句子，才能在新稿里把它们留在原处。
  List<AsrCue> cues = const <AsrCue>[];
  bool complete = false;

  Future<void> refresh(LiveTranscript source) async {
    final AsrTranscribeResult? result = source.result;
    if (result != null) {
      cues = await finalTranscript(result);
      complete = true;
      return;
    }
    if (source.count == 0 || source.stopped) return;
    final TranscriptBatch batch = await source.readBatch(_offset);
    if (source.stopped || source.result != null) return;
    _offset = batch.offset;
    if (batch.cues.isEmpty) return;
    final List<AsrCue> merged = List<AsrCue>.of(cues);
    for (final AsrCue cue in batch.cues..sort(_compare)) {
      merged.insert(_countUntil(merged, cue.audioFileIndex, cue.startMs), cue);
    }
    cues = merged;
  }

  /// 正在读的一句；停在两句之间或读过了稿子末尾时是 -1。
  int active(int file, int ms) {
    final int i = _countUntil(cues, file, ms) - 1;
    if (i < 0 || cues[i].audioFileIndex != file || ms >= cues[i].endMs) {
      return -1;
    }
    return i;
  }
}
