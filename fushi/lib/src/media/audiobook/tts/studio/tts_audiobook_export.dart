/// 把一本已入库的有声书（EPUB 配音频，TTS 制作的或用户导入的都行）导出成单个
/// M4B：各音频文件 `-c copy` 拼接，章节标记来自 EPUB 目录（经 FFMETADATA），书名 /
/// 作者 / 封面写进元数据，单时间轴字幕作为 `mov_text` 字幕轨**封进 M4B 里**（反馈
/// iUtGmIlZiD：以前字幕另写一份旁挂 `.srt`、M4B 里既没有字幕也没有封面）。
///
/// 各文件的流参数不能直接拷贝拼接（编码 / 档次 / 位深 / 采样率 / 声道不一致，或编码
/// 进不了 M4B）时，判定（`audiobook_export_audio_plan.dart`）给出「需要重新编码」：
/// 先问用户（[exportAudiobookM4b] 的 `confirmReencode`），同意后把每个文件单独转成
/// 统一参数的 AAC，再走与拷贝**同一条**封装路径——章节、封面、元数据、字幕两条路
/// 完全一样。
///
/// 需要的 ffmpeg 能力（concat / ffmetadata / srt 解封装、mov_text 编码器、ipod 或 mp4
/// 封装；重新编码时再加 aac 编码器）先探测；缺了抛 `export_unsupported`（消息列出缺
/// 什么），不靠跑一遍失败再猜——统一 FFmpeg 的能力下限
/// `tool/ffmpeg-unified/capabilities.json` 全平台都带这几样。
/// 封面优先用书库里的封面图（JPEG / PNG，需要 image2 解封装器）；书库没有可用封面时
/// 取第一个音频文件自带的封面（纯转录有声书的封面只在源音频里）。两处都没有才不嵌。
///
/// 播放页「导出当前字幕」（[buildAudiobookSubtitleSrt]）与这里共用同一套单时间轴：
/// 多文件书按探测出的真实文件时长累加偏移。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show serializeAudioCuesToSrt;
import 'package:fushi_engine/media/audio/mp4_audio_frames.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/media/video/ffmpeg_watched_run.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart'
    show TtsRenderCancelToken, TtsRenderCancelled;
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/audiobook_duration_probe.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_export_audio_plan.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi_engine/media/audio/mp4_presentation_duration.dart'
    show readMp4PresentationDurationMs;
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 导出失败。[code]：`export_unsupported`（本机 ffmpeg 缺能力，[message] 说明缺
/// 什么）或 `export_failed`（其它失败）。音频格式不一致不再是失败：判定给出重新编码，
/// 由用户确认。
class AudiobookExportFailure implements Exception {
  const AudiobookExportFailure(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'AudiobookExportFailure($code: $message)';
}

/// 移动端分享导出的暂存目录名（在系统临时目录下，app 自管）。

/// 准备一次移动端分享导出的暂存目录 [root]：先删掉上一次导出留下的整本 M4B 与
/// `.srt`，再建一个空目录给这一次用。
///
/// 这一次的文件不能在分享返回后立刻删：`FushiShare.shareFiles` 走非结果变体，
/// 面板**呈现**后 Future 就完成了，用户选中的目标 App 可能还在读文件。所以由 app
/// 自管这个固定目录、下一次导出前清旧的——任何时刻最多留一次导出的体积，而不是
/// 每导出一次就在临时目录里多留一整本书。
Future<Directory> prepareTtsAudiobookShareStagingDir(Directory root) async {
  if (await root.exists()) await root.delete(recursive: true);
  return root.create(recursive: true);
}

/// `ffmpeg -demuxers` / `-muxers` 的输出里有没有某个格式。行形如
/// ` D   concat   …` / `  E  mp4   …` / ` DE  matroska,webm  …`。
bool ffmpegFormatsListHas(String output, String format, {required bool demux}) {
  for (final String line in output.split('\n')) {
    final List<String> tokens = line.trim().split(RegExp(r'\s+'));
    if (tokens.length < 2) continue;
    final String flags = tokens[0];
    if (!RegExp(r'^[DE.d]{1,3}$').hasMatch(flags)) continue;
    int nameAt = 1;
    // 设备标记单独成列的写法（`D d dshow`）。
    if (tokens[1] == 'd' && tokens.length > 2) nameAt = 2;
    final String names = tokens[nameAt];
    if (names == '=') continue;
    if (!flags.contains(demux ? 'D' : 'E')) continue;
    if (names.split(',').contains(format)) return true;
  }
  return false;
}

/// `ffmpeg -encoders` 的输出里有没有某个编码器。行形如
/// ` S..... mov_text             3GPP Timed Text subtitle`（首列 6 位能力标记，
/// 首位是类型 V / A / S）；表头的 ` V..... = Video` 与 `------` 不算。
bool ffmpegEncodersListHas(String output, String encoder) {
  for (final String line in output.split('\n')) {
    final List<String> tokens = line.trim().split(RegExp(r'\s+'));
    if (tokens.length < 2) continue;
    if (!RegExp(r'^[VAS][A-Z.]{5}$').hasMatch(tokens[0])) continue;
    if (tokens[1] == '=') continue;
    if (tokens[1] == encoder) return true;
  }
  return false;
}

/// 导出要用到的 ffmpeg 能力。
class AudiobookExportCapabilities {
  const AudiobookExportCapabilities({
    required this.concat,
    required this.ffmetadata,
    required this.ipod,
    required this.mp4,
    required this.image2,
    required this.srt,
    required this.movText,
    required this.aacEncoder,
  });

  factory AudiobookExportCapabilities.parse({
    required String demuxers,
    required String muxers,
    required String encoders,
  }) => AudiobookExportCapabilities(
    concat: ffmpegFormatsListHas(demuxers, 'concat', demux: true),
    ffmetadata: ffmpegFormatsListHas(demuxers, 'ffmetadata', demux: true),
    ipod: ffmpegFormatsListHas(muxers, 'ipod', demux: false),
    mp4: ffmpegFormatsListHas(muxers, 'mp4', demux: false),
    image2: ffmpegFormatsListHas(demuxers, 'image2', demux: true),
    srt: ffmpegFormatsListHas(demuxers, 'srt', demux: true),
    movText: ffmpegEncodersListHas(encoders, 'mov_text'),
    aacEncoder: ffmpegEncodersListHas(encoders, 'aac'),
  );

  final bool concat;
  final bool ffmetadata;
  final bool ipod;
  final bool mp4;

  /// 读封面图片文件（没有就只能用音频文件自带的封面）。
  final bool image2;

  /// 读字幕：单时间轴 SRT 作为一路输入。
  final bool srt;

  /// MP4 系封装里的字幕轨只能是 `mov_text`（tx3g），SRT 不能直接 copy 进去。
  final bool movText;

  /// AAC 编码器：只有要重新编码时才需要（判定见 [planAudiobookExportAudio]），
  /// 不进 [missing]。
  final bool aacEncoder;

  /// 缺的必需能力（空 = 能导出）。
  List<String> get missing => <String>[
    if (!concat) 'concat demuxer',
    if (!ffmetadata) 'ffmetadata demuxer',
    if (!ipod && !mp4) 'ipod/mp4 muxer',
    if (!srt) 'srt demuxer',
    if (!movText) 'mov_text encoder',
  ];
}

/// `ffmpeg -i <file>` 输出里第一路**封面**流（`(attached pic)` 且编码是 MJPEG /
/// PNG——MP4 封面只认这两种）的流下标；没有返回 null。行形如
/// `Stream #0:1[0x0](und): Video: mjpeg (Baseline), yuvj420p(pc), 600x600, 90k tbr,
/// 90k tbn (attached pic)`。
int? parseFfmpegAttachedPicStream(String output) {
  for (final String line in output.split('\n')) {
    if (!line.contains('(attached pic)')) continue;
    final RegExpMatch? m = RegExp(
      r'Stream #\d+:(\d+)[^:]*:\s*Video:\s*(mjpeg|png)\b',
    ).firstMatch(line);
    if (m != null) return int.parse(m.group(1)!);
  }
  return null;
}

/// M4B 的一个章节标记（单时间轴毫秒）。
class AudiobookExportChapter {
  const AudiobookExportChapter({
    required this.startMs,
    required this.endMs,
    required this.title,
  });

  final int startMs;
  final int endMs;
  final String title;
}

/// 由单时间轴 cue 生成章节：cue 换到另一个**有目录标题**的 spine 章时开新章；没有
/// 目录标题的 spine 文件（一个目录项拆成多个 xhtml、正文外的匹配残片）并入前一章。
/// 第一章从 0 开始，每章结束于下一章开始，最后一章结束于 [totalMs]。
List<AudiobookExportChapter> buildAudiobookExportChapters({
  required List<AudioCue> timelineCues,
  required int totalMs,
  required String? Function(String href) titleFor,
  required String fallbackTitle,
}) {
  final List<({int startMs, String title})> starts =
      <({int startMs, String title})>[];
  String? currentHref;
  for (final AudioCue cue in timelineCues) {
    if (cue.chapterHref == currentHref) continue;
    currentHref = cue.chapterHref;
    final String? title = titleFor(cue.chapterHref);
    if (title == null) {
      if (starts.isEmpty) starts.add((startMs: 0, title: fallbackTitle));
      continue;
    }
    if (starts.isNotEmpty && starts.last.title == title) continue;
    starts.add((startMs: starts.isEmpty ? 0 : cue.startMs, title: title));
  }
  if (starts.isEmpty) starts.add((startMs: 0, title: fallbackTitle));
  return <AudiobookExportChapter>[
    for (int i = 0; i < starts.length; i++)
      AudiobookExportChapter(
        startMs: starts[i].startMs,
        endMs: i + 1 < starts.length ? starts[i + 1].startMs : totalMs,
        title: starts[i].title,
      ),
  ];
}

/// FFMETADATA1 的值转义：`=` `;` `#` `\` 与换行前加反斜杠。
String escapeFfmetadata(String value) => value.replaceAllMapped(
  RegExp(r'[=;#\\\n]'),
  (Match m) => '\\${m.group(0)}',
);

/// FFMETADATA1 文本：全局元数据 + 每章一个 `[CHAPTER]`（时基毫秒）。
String buildFfmetadata({
  required String title,
  String? artist,
  required List<AudiobookExportChapter> chapters,
}) {
  final StringBuffer sb = StringBuffer(';FFMETADATA1\n')
    ..writeln('title=${escapeFfmetadata(title)}')
    ..writeln('album=${escapeFfmetadata(title)}')
    ..writeln('genre=Audiobook');
  if (artist != null && artist.trim().isNotEmpty) {
    sb
      ..writeln('artist=${escapeFfmetadata(artist.trim())}')
      ..writeln('album_artist=${escapeFfmetadata(artist.trim())}');
  }
  for (final AudiobookExportChapter c in chapters) {
    sb
      ..writeln()
      ..writeln('[CHAPTER]')
      ..writeln('TIMEBASE=1/1000')
      ..writeln('START=${c.startMs}')
      ..writeln('END=${c.endMs}')
      ..writeln('title=${escapeFfmetadata(c.title)}');
  }
  return sb.toString();
}

/// M4B 封面的来源：一张图片文件（[streamIndex] 为 null，取它的视频流），或某个
/// 音频文件里自带的封面流（[streamIndex] = 该文件里的流下标）。
class AudiobookExportCover {
  /// 书库里的封面图（JPEG / PNG）。
  const AudiobookExportCover.image(this.path) : streamIndex = null;

  /// 音频文件 [path] 里第 [streamIndex] 路流（`(attached pic)` 的 MJPEG / PNG）。
  const AudiobookExportCover.embedded(this.path, int this.streamIndex);

  final String path;
  final int? streamIndex;

  /// `-map` 的流选择（[input] 是它在 ffmpeg 输入里的下标）。
  String mapSpec(int input) =>
      streamIndex == null ? '$input:v:0' : '$input:$streamIndex';
}

/// [joinAudiobookTracks] 的产物：[path] 是接好的单个文件，[durationsMs] 是每个来源文件在它
/// 里面占的时长（按各文件声音起点的间隔，累加不带舍入误差）。
typedef AudiobookJoinedAudio = ({String path, List<int> durationsMs});

/// 帧数据超过这么多就不自己接（采样表用 32 位偏移）。
const int _kMaxJoinedBytes = 0xF0000000;

/// 把 [files] 的编码帧原样接成 [outputPath]。
///
/// 不能交给 ffmpeg 的 concat 直接拷贝：它把每个文件的编码器前导与末帧补齐都留在声音里，而
/// 按呈现时长累加的时间轴不含它们，字幕与章节每过一个文件就早 20～50 毫秒，越往后越多
/// （BUG-6437）。这里按真实帧数算每个文件的起点，前导只在整个文件开头扣一次。
///
/// 有文件不是逐帧可读的 MP4 / M4A（MP3、FLAC…）、编码参数不同，或总量太大时返回 null。
Future<AudiobookJoinedAudio?> joinAudiobookTracks({
  required List<String> files,
  required String outputPath,
}) async {
  final List<Mp4AudioTrack> tracks = <Mp4AudioTrack>[];
  int bytes = 0;
  for (final String file in files) {
    final Mp4AudioTrack track;
    try {
      track = await readMp4AudioTrack(file);
    } on FormatException {
      return null;
    } on FileSystemException {
      // 读不到的文件交给 ffmpeg，由它的失败信息如实报出来。
      return null;
    }
    if (tracks.isNotEmpty &&
        (track.codec != tracks.first.codec ||
            track.sampleRate != tracks.first.sampleRate ||
            track.samplesPerFrame != tracks.first.samplesPerFrame)) {
      return null;
    }
    tracks.add(track);
    for (final int size in track.sizes) {
      bytes += size;
    }
  }
  if (tracks.isEmpty || bytes > _kMaxJoinedBytes) return null;
  await writeMp4AudioFrames(
    outputPath: outputPath,
    runs: <Mp4FrameRun>[
      for (final Mp4AudioTrack t in tracks) Mp4FrameRun.whole(t),
    ],
  );
  int msOf(int samples) => (samples * 1000 / tracks.first.sampleRate).round();
  final List<int> startsMs = <int>[];
  int at = 0;
  for (final Mp4AudioTrack t in tracks) {
    startsMs.add(msOf(at + t.primingSamples - tracks.first.primingSamples));
    at += t.frameCount * t.samplesPerFrame;
  }
  startsMs.add(msOf(at - tracks.first.primingSamples));
  return (
    path: outputPath,
    durationsMs: <int>[
      for (int i = 0; i < tracks.length; i++) startsMs[i + 1] - startsMs[i],
    ],
  );
}

/// 导出的 ffmpeg 参数。输入依次是：0 音频（接好的单个文件 [joinedPath]，没有时是拼接清单
/// [listPath]）、1 FFMETADATA、（有字幕时）字幕 SRT、
/// （有封面时）封面来源。字幕转 `mov_text` 封进去，音频与封面照旧 `-c copy`。
List<String> buildAudiobookExportArgs({
  required String listPath,
  String? joinedPath,
  required String metadataPath,
  required AudiobookExportCover? cover,
  required String? subtitlePath,
  required String muxer,
  required String outputPath,
}) {
  final int? subtitleInput = subtitlePath == null ? null : 2;
  final int? coverInput = cover == null ? null : (subtitlePath == null ? 2 : 3);
  return <String>[
    '-y',
    if (joinedPath != null) ...<String>['-i', joinedPath] else ...<String>[
      '-f',
      'concat',
      '-safe',
      '0',
      '-i',
      listPath,
    ],
    '-f',
    'ffmetadata',
    '-i',
    metadataPath,
    if (subtitlePath != null) ...<String>['-f', 'srt', '-i', subtitlePath],
    if (cover != null) ...<String>['-i', cover.path],
    '-map',
    '0:a',
    if (subtitleInput != null) ...<String>['-map', '$subtitleInput:s:0'],
    if (cover != null && coverInput != null) ...<String>[
      '-map',
      cover.mapSpec(coverInput),
    ],
    '-map_metadata',
    '1',
    '-map_chapters',
    '1',
    '-c',
    'copy',
    if (subtitleInput != null) ...<String>['-c:s', 'mov_text'],
    if (cover != null) ...<String>['-disposition:v:0', 'attached_pic'],
    '-f',
    muxer,
    outputPath,
  ];
}

/// 一个音频文件的探测结果：真实时长、第一条音频流的参数与自带封面流下标（没有
/// 为 null）。
typedef AudiobookProbedAudio = ({
  int durationMs,
  AudiobookAudioStreamParams audio,
  int? attachedPicStream,
});

/// 探测一个音频文件。MP4 系取容器里的精确呈现时长（`ffmpeg -i` 的 Duration 只到
/// 10 毫秒且含编码器延迟）；读不出时长或音频流抛 `export_failed`。
Future<AudiobookProbedAudio> _probeAudioFile(
  FfmpegBackend backend,
  String path,
) async {
  final FfmpegRunResult probe = await _query(backend, <String>[
    '-hide_banner',
    '-i',
    path,
  ]);
  // 时长判据与导入时的 cue 归文件同一份（BUG-5957）；流参数的解析也只有一份
  // （parseFfmpegAudioStreamParams）。
  final int? duration = await audioDurationMsFromFfmpegProbe(
    path,
    probe.output,
  );
  final AudiobookAudioStreamParams? audio = parseFfmpegAudioStreamParams(
    probe.output,
  );
  if (duration == null || duration <= 0 || audio == null) {
    throw AudiobookExportFailure(
      'export_failed',
      'cannot read ${p.basename(path)}: ${probe.failureSummary}',
    );
  }
  return (
    durationMs: duration,
    audio: audio,
    attachedPicStream: parseFfmpegAttachedPicStream(probe.output),
  );
}

/// 各音频文件的真实时长（毫秒，按 [files] 顺序），单时间轴的偏移按它累加。
Future<List<int>> probeAudiobookFileDurationsMs(List<String> files) async {
  final FfmpegBackend backend = resolveFfmpegBackend();
  return <int>[
    for (final String path in files)
      (await _probeAudioFile(backend, path)).durationMs,
  ];
}

/// 播放页「导出当前字幕」的 SRT 正文（反馈 iUtGmIlZiD）：[cues]（文件内时间）摆到
/// 整本单时间轴上再序列化——与 M4B 里封的字幕同一套时间轴。
///
/// 单文件书不需要文件时长；多文件书要 [audioPaths] 全在本地，按 [probeDurations]
/// （缺省 = [probeAudiobookFileDurationsMs]，真实时长）累加偏移。不用 cue 推出的
/// 「文件时长」：它止于每个文件的末句，片尾静音不在里面，拿它拼出的时间轴会让后面
/// 每个文件的字幕都提前。没有字幕 / cue 指向不存在的文件 / 文件不在本地时抛
/// `export_failed`。
Future<String> buildAudiobookSubtitleSrt({
  required List<AudioCue> cues,
  required List<String> audioPaths,
  Future<List<int>> Function(List<String> files)? probeDurations,
}) async => serializeAudioCuesToSrt(
  await buildAudiobookSubtitleTimeline(
    cues: cues,
    audioPaths: audioPaths,
    probeDurations: probeDurations,
  ),
);

/// 导出和逐句校对共用整书时间轴，避免把各音频分卷的局部时间写到同一个文件里。
Future<List<AudioCue>> buildAudiobookSubtitleTimeline({
  required List<AudioCue> cues,
  required List<String> audioPaths,
  Future<List<int>> Function(List<String> files)? probeDurations,
}) async {
  if (cues.isEmpty) {
    throw const AudiobookExportFailure('export_failed', 'no subtitles');
  }
  final List<AudioCue> sorted = List<AudioCue>.of(cues)..sort(_byFileThenStart);
  int lastFile = 0;
  for (final AudioCue cue in sorted) {
    if (cue.audioFileIndex < 0) {
      throw AudiobookExportFailure(
        'export_failed',
        'cue points at audio file ${cue.audioFileIndex}',
      );
    }
    if (cue.audioFileIndex > lastFile) lastFile = cue.audioFileIndex;
  }
  final List<int> durations;
  if (lastFile == 0) {
    durations = const <int>[0];
  } else {
    if (lastFile >= audioPaths.length) {
      throw AudiobookExportFailure(
        'export_failed',
        'cue points at audio file $lastFile of ${audioPaths.length}',
      );
    }
    final List<String> files = audioPaths.sublist(0, lastFile + 1);
    for (final String path in files) {
      if (!await File(path).exists()) {
        throw AudiobookExportFailure(
          'export_failed',
          'audio file missing: ${p.basename(path)}',
        );
      }
    }
    durations = await (probeDurations ?? probeAudiobookFileDurationsMs)(files);
  }
  return ttsCuesOnSingleTimeline(sorted, fileDurationsMs: durations);
}

int _byFileThenStart(AudioCue a, AudioCue b) {
  final int byFile = a.audioFileIndex.compareTo(b.audioFileIndex);
  return byFile != 0 ? byFile : a.startMs.compareTo(b.startMs);
}

/// 导出走到哪一步。
enum AudiobookExportPhase {
  /// 探测 ffmpeg 能力与各文件参数。
  preparing,

  /// 等用户决定要不要重新编码（确认框开着）。此时还没开始导出，界面不显示进度与
  /// 取消——拒绝即结束，同意后才进入 [reencoding]。
  awaitingConfirmation,

  /// 逐个文件重新编码（只在判定需要时出现）。
  reencoding,

  /// 拼接 + 写章节 / 封面 / 元数据 / 字幕。
  packaging,
}

/// 导出进度。[fraction] 是整次导出的 0..1（准备阶段为 null = 不定）；重新编码阶段
/// [filesDone] / [filesTotal] 给出第几个文件。
class AudiobookExportProgress {
  const AudiobookExportProgress({
    required this.phase,
    required this.fraction,
    this.filesDone = 0,
    this.filesTotal = 0,
  });

  final AudiobookExportPhase phase;
  final double? fraction;
  final int filesDone;
  final int filesTotal;
}

/// 重新编码阶段占整次导出进度的份额（其余是封装；封装只是搬包，快得多）。
const double kAudiobookReencodeProgressShare = 0.9;

/// 导出一本有声书需要的库内数据（从数据库读出，见 [loadAudiobookExportSource]）。
class AudiobookExportSource {
  const AudiobookExportSource({
    required this.title,
    required this.author,
    required this.coverPath,
    required this.files,
    required this.cues,
    required this.chapterTitleFor,
  });

  final String title;
  final String? author;

  /// 书库封面图（可能为 null / 不可用，由 [exportAudiobookM4b] 检查）。
  final String? coverPath;

  /// 音频文件，按播放顺序，全部在本地。
  final List<String> files;

  /// 文件内时间的 cue（`audioFileIndex` 都落在 [files] 里），按文件再按开始排序。
  final List<AudioCue> cues;

  /// spine 章 href → 目录标题（没有目录标题返回 null，并入前一章）。
  final String? Function(String href) chapterTitleFor;
}

/// 从库里读出 [bookKey] 的导出数据：书名 / 作者 / 封面、音频文件（必须全部还在）、
/// cue 与 EPUB 目录标题。缺书 / 缺有声书 / 缺文件 / cue 越界抛 `export_failed`。
Future<AudiobookExportSource> loadAudiobookExportSource({
  required FushiDatabase database,
  required String bookKey,
}) async {
  final EpubBookRow? row = await database.getEpubBook(bookKey);
  if (row == null) {
    throw const AudiobookExportFailure('export_failed', 'book not found');
  }
  final AudiobookRepository repo = AudiobookRepository(database);
  final Audiobook? audiobook = await repo.registrationForBook(bookKey);
  if (audiobook == null) {
    throw const AudiobookExportFailure('export_failed', 'no audiobook');
  }
  final List<String> files = await _audioFiles(audiobook);
  final List<AudioCue> cues = await repo.cuesForBook(bookKey)
    ..sort(_byFileThenStart);
  for (final AudioCue cue in cues) {
    if (cue.audioFileIndex < 0 || cue.audioFileIndex >= files.length) {
      throw AudiobookExportFailure(
        'export_failed',
        'cue points at audio file ${cue.audioFileIndex} of ${files.length}',
      );
    }
  }
  final Map<int, String> tocTitles = <int, String>{};
  EpubBook? book;
  final ({EpubBookRow row, EpubBook book})? loaded = await loadEpubForStudio(
    database,
    bookKey,
  );
  if (loaded != null) {
    book = loaded.book;
    void walk(List<EpubTocItem> items) {
      for (final EpubTocItem item in items) {
        final int index = loaded.book.chapterIndexForHref(item.href);
        final String label = item.label.trim();
        if (index >= 0 && label.isNotEmpty) {
          tocTitles.putIfAbsent(index, () => label);
        }
        walk(item.children);
      }
    }

    walk(loaded.book.toc);
  }
  return AudiobookExportSource(
    title: row.title,
    author: row.author,
    coverPath: row.coverPath,
    files: files,
    cues: cues,
    chapterTitleFor: (String href) {
      final EpubBook? b = book;
      if (b == null) return null;
      return tocTitles[b.chapterIndexForHref(href)];
    },
  );
}

/// 导出 [bookKey] 的有声书为 [outputPath]（建议 `.m4b`）：读库
/// （[loadAudiobookExportSource]）后交给 [exportAudiobookM4b]，参数含义见那里。
Future<String?> exportTtsAudiobookM4b({
  required FushiDatabase database,
  required String bookKey,
  required String outputPath,
  required void Function(AudiobookExportProgress progress) onProgress,
  required Future<bool> Function(AudiobookExportReencode plan) confirmReencode,
  bool aacCompatibility = false,
  TtsRenderCancelToken? cancel,
}) async {
  final AudiobookExportSource source = await loadAudiobookExportSource(
    database: database,
    bookKey: bookKey,
  );
  return exportAudiobookM4b(
    backend: resolveFfmpegBackend(),
    source: source,
    outputPath: outputPath,
    onProgress: onProgress,
    confirmReencode: confirmReencode,
    aacCompatibility: aacCompatibility,
    cancel: cancel,
    logLabel: bookKey,
  );
}

/// 把 [source] 导出为 [outputPath]，返回输出路径；用户拒绝重新编码返回 null（什么都
/// 不写）。字幕与封面都封在这一个文件里，不旁写 `.srt`。
///
/// 判定（[planAudiobookExportAudio]）要重新编码时先 await [confirmReencode]（给出
/// 原因与目标参数），同意才继续。[cancel] 触发时强杀正在跑的 ffmpeg 并抛
/// [TtsRenderCancelled]。任何结局（成功、失败、取消）都不留半成品：先写同目录的
/// `.part` 文件与 `.export_*` 临时目录，成功才改名成 [outputPath]，`finally` 里删掉
/// 两者；已存在的 [outputPath] 只在成功时被替换。
Future<String?> exportAudiobookM4b({
  required FfmpegBackend backend,
  required AudiobookExportSource source,
  required String outputPath,
  required void Function(AudiobookExportProgress progress) onProgress,
  required Future<bool> Function(AudiobookExportReencode plan) confirmReencode,
  bool aacCompatibility = false,
  TtsRenderCancelToken? cancel,
  String logLabel = '',
}) async {
  final TtsRenderCancelToken token = cancel ?? TtsRenderCancelToken();
  final List<String> files = source.files;
  if (files.isEmpty) {
    throw const AudiobookExportFailure('export_failed', 'no audio files');
  }
  onProgress(
    const AudiobookExportProgress(
      phase: AudiobookExportPhase.preparing,
      fraction: null,
    ),
  );
  final AudiobookExportCapabilities caps = AudiobookExportCapabilities.parse(
    demuxers: (await _query(backend, <String>[
      '-hide_banner',
      '-demuxers',
    ])).output,
    muxers: (await _query(backend, <String>['-hide_banner', '-muxers'])).output,
    encoders: (await _query(backend, <String>[
      '-hide_banner',
      '-encoders',
    ])).output,
  );
  if (caps.missing.isNotEmpty) {
    throw AudiobookExportFailure(
      'export_unsupported',
      'ffmpeg lacks: ${caps.missing.join(', ')}',
    );
  }

  final List<AudiobookProbedAudio> probed = <AudiobookProbedAudio>[];
  for (final String path in files) {
    token.throwIfCancelled();
    probed.add(await _probeAudioFile(backend, path));
  }
  final AudiobookExportAudioPlan plan = planAudiobookExportAudio(
    sources: <AudiobookAudioStreamParams>[
      for (final AudiobookProbedAudio a in probed) a.audio,
    ],
    canEncodeAac: caps.aacEncoder,
    aacCompatibility: aacCompatibility,
  );
  switch (plan) {
    case AudiobookExportImpossible(:final List<String> missing):
      throw AudiobookExportFailure(
        'export_unsupported',
        'ffmpeg lacks: ${missing.join(', ')}',
      );
    case AudiobookExportReencode():
      onProgress(
        const AudiobookExportProgress(
          phase: AudiobookExportPhase.awaitingConfirmation,
          fraction: null,
        ),
      );
      if (!await confirmReencode(plan)) return null;
      token.throwIfCancelled();
      // 同意后回到「准备」，界面重新显示进度与取消，直到第一个文件开始编码。
      onProgress(
        const AudiobookExportProgress(
          phase: AudiobookExportPhase.preparing,
          fraction: null,
        ),
      );
    case AudiobookExportCopy():
      break;
  }

  final Completer<void> cancelled = Completer<void>();
  token.onCancel(() {
    if (!cancelled.isCompleted) cancelled.complete();
  });
  final File output = File(outputPath);
  await output.parent.create(recursive: true);
  final Directory work = await Directory(
    output.parent.path,
  ).createTemp('.export_');
  final String partPath = p.join(
    output.parent.path,
    '${p.basenameWithoutExtension(outputPath)}.part${p.extension(outputPath)}',
  );
  try {
    // 拼接的输入：拷贝时就是源文件，重新编码时是统一参数后的中间文件。时长按实际
    // 进拼接的文件取，单时间轴（字幕 / 章节）与拼出来的音频一致。
    final List<String> concatFiles;
    final List<int> probedDurations;
    final bool ipodCodec;
    switch (plan) {
      case AudiobookExportReencode(:final AudiobookReencodeTarget target):
        final ({List<String> files, List<int> durationsMs}) encoded =
            await _reencodeAll(
              backend: backend,
              files: files,
              sourceDurationsMs: <int>[
                for (final AudiobookProbedAudio a in probed) a.durationMs,
              ],
              target: target,
              workDir: work.path,
              token: token,
              cancelled: cancelled.future,
              onProgress: onProgress,
              logLabel: logLabel,
            );
        concatFiles = encoded.files;
        probedDurations = encoded.durationsMs;
        ipodCodec = true;
      case AudiobookExportCopy(:final bool ipodCompatible):
        concatFiles = files;
        probedDurations = <int>[
          for (final AudiobookProbedAudio a in probed) a.durationMs,
        ];
        ipodCodec = ipodCompatible;
      case AudiobookExportImpossible():
        throw StateError('unreachable');
    }
    // 只有一个文件时没有相接的误差，直接交给 ffmpeg。
    final AudiobookJoinedAudio? joined = concatFiles.length < 2
        ? null
        : await joinAudiobookTracks(
            files: concatFiles,
            outputPath: p.join(work.path, 'joined.m4a'),
          );
    token.throwIfCancelled();
    final List<int> durations = joined?.durationsMs ?? probedDurations;
    final double packagingStart = plan is AudiobookExportReencode
        ? kAudiobookReencodeProgressShare
        : 0;
    int totalMs = 0;
    for (final int d in durations) {
      totalMs += d;
    }
    final List<AudioCue> timeline = ttsCuesOnSingleTimeline(
      source.cues,
      fileDurationsMs: durations,
    );
    final List<AudiobookExportChapter> chapters = buildAudiobookExportChapters(
      timelineCues: timeline,
      totalMs: totalMs,
      titleFor: source.chapterTitleFor,
      fallbackTitle: source.title,
    );

    final String listPath = p.join(work.path, 'files.ffconcat');
    await File(listPath).writeAsString(
      buildTtsConcatList(<({String path, int durationMs})>[
        for (int i = 0; i < concatFiles.length; i++)
          (path: concatFiles[i], durationMs: durations[i]),
      ]),
      flush: true,
    );
    final String metadataPath = p.join(work.path, 'metadata.txt');
    await File(metadataPath).writeAsString(
      buildFfmetadata(
        title: source.title,
        artist: source.author,
        chapters: chapters,
      ),
      flush: true,
    );
    // 字幕封进 M4B（mov_text 轨）；没有 cue 的书（只听不挂字幕）就不带字幕轨。
    String? subtitlePath;
    if (timeline.isNotEmpty) {
      subtitlePath = p.join(work.path, 'subtitles.srt');
      await File(
        subtitlePath,
      ).writeAsString(serializeAudioCuesToSrt(timeline), flush: true);
    }
    // 封面取自书库或**原始**第一个音频文件（重新编码的中间文件不带封面）。
    final AudiobookExportCover? cover = pickAudiobookExportCover(
      libraryCover: caps.image2 ? _usableCover(source.coverPath) : null,
      firstAudioPath: files.first,
      firstAudioCoverStream: probed.first.attachedPicStream,
    );
    // ipod 封装器只收 kAudiobookIpodCodecs；其余能拷贝的编码（MP3 / FLAC / Opus /
    // PCM …）走通用 mp4（扩展名仍是 .m4b）。
    final String muxer = caps.ipod && ipodCodec ? 'ipod' : 'mp4';
    if (muxer == 'mp4' && !caps.mp4) {
      throw const AudiobookExportFailure(
        'export_unsupported',
        'ffmpeg lacks: mp4 muxer',
      );
    }
    final List<String> args = buildAudiobookExportArgs(
      listPath: listPath,
      joinedPath: joined?.path,
      metadataPath: metadataPath,
      cover: cover,
      subtitlePath: subtitlePath,
      muxer: muxer,
      outputPath: partPath,
    );
    token.throwIfCancelled();
    void report(double packaged) => onProgress(
      AudiobookExportProgress(
        phase: AudiobookExportPhase.packaging,
        fraction: packagingStart + (1 - packagingStart) * packaged,
      ),
    );
    report(0);
    final FfmpegRunResult result = await _runWatchedOrPlain(
      backend,
      args,
      cancelled: cancelled.future,
      stallTimeout: const Duration(seconds: 120),
      plainTimeout: Duration(minutes: 5, milliseconds: totalMs ~/ 10),
      onProcessed: (Duration processed) {
        if (totalMs <= 0) return;
        report((processed.inMilliseconds / totalMs).clamp(0.0, 1.0));
      },
    );
    token.throwIfCancelled();
    final File part = File(partPath);
    if (!result.isSuccess || !await part.exists() || await part.length() == 0) {
      ErrorLogService.instance.log(
        'AudiobookExport($logLabel)',
        result.failureSummary,
        StackTrace.current,
      );
      throw AudiobookExportFailure('export_failed', result.failureSummary);
    }
    if (await output.exists()) await output.delete();
    await part.rename(outputPath);
    report(1);
    return outputPath;
  } finally {
    final File part = File(partPath);
    if (await part.exists()) await part.delete();
    if (await work.exists()) await work.delete(recursive: true);
  }
}

/// 把 [files] 逐个重新编码成 [target] 的 AAC，写进 [workDir]；返回中间文件与它们的
/// 精确呈现时长。每个文件用自己的解码器解（不经 concat 解封装器），失败抛
/// `export_failed`（消息带文件名），取消抛 [TtsRenderCancelled]。
Future<({List<String> files, List<int> durationsMs})> _reencodeAll({
  required FfmpegBackend backend,
  required List<String> files,
  required List<int> sourceDurationsMs,
  required AudiobookReencodeTarget target,
  required String workDir,
  required TtsRenderCancelToken token,
  required Future<void> cancelled,
  required void Function(AudiobookExportProgress progress) onProgress,
  required String logLabel,
}) async {
  int totalSourceMs = 0;
  for (final int d in sourceDurationsMs) {
    totalSourceMs += d;
  }
  final List<String> outFiles = <String>[];
  final List<int> outDurations = <int>[];
  int doneMs = 0;
  for (int i = 0; i < files.length; i++) {
    token.throwIfCancelled();
    void report(int processedMs) => onProgress(
      AudiobookExportProgress(
        phase: AudiobookExportPhase.reencoding,
        fraction: totalSourceMs <= 0
            ? null
            : kAudiobookReencodeProgressShare *
                  ((doneMs + processedMs) / totalSourceMs).clamp(0.0, 1.0),
        filesDone: i,
        filesTotal: files.length,
      ),
    );
    report(0);
    final String outPath = p.join(
      workDir,
      'audio_${i.toString().padLeft(4, '0')}.m4a',
    );
    final int sourceMs = sourceDurationsMs[i];
    final FfmpegRunResult result = await _runWatchedOrPlain(
      backend,
      buildAudiobookReencodeArgs(
        inputPath: files[i],
        target: target,
        outputPath: outPath,
      ),
      cancelled: cancelled,
      stallTimeout: const Duration(seconds: 120),
      plainTimeout: Duration(minutes: 5, milliseconds: sourceMs),
      onProcessed: (Duration processed) =>
          report(processed.inMilliseconds.clamp(0, sourceMs)),
    );
    token.throwIfCancelled();
    final File out = File(outPath);
    if (!result.isSuccess || !await out.exists() || await out.length() == 0) {
      ErrorLogService.instance.log(
        'AudiobookExport($logLabel) re-encode ${p.basename(files[i])}',
        result.failureSummary,
        StackTrace.current,
      );
      throw AudiobookExportFailure(
        'export_failed',
        'cannot re-encode ${p.basename(files[i])}: ${result.failureSummary}',
      );
    }
    final int? exact = await readMp4PresentationDurationMs(outPath);
    outFiles.add(outPath);
    outDurations.add(exact != null && exact > 0 ? exact : sourceMs);
    doneMs += sourceMs;
  }
  return (files: outFiles, durationsMs: outDurations);
}

/// 观察式运行（按进度判活、可取消，桌面 CLI 与移动端 ffmpeg-kit 都支持）；不支持的
/// 后端（测试替身）退回 [FfmpegBackend.run] 的总时长预算。
Future<FfmpegRunResult> _runWatchedOrPlain(
  FfmpegBackend backend,
  List<String> args, {
  required Future<void> cancelled,
  required Duration stallTimeout,
  required Duration plainTimeout,
  required void Function(Duration processed) onProcessed,
}) => switch (backend) {
  final FfmpegWatchedRunner watched => watched.runWatched(
    args,
    FfmpegWatch(
      stallTimeout: stallTimeout,
      onProgress: onProcessed,
      cancel: cancelled,
    ),
  ),
  final FfmpegBackend plain => plain.run(args, plainTimeout),
};

Future<FfmpegRunResult> _query(FfmpegBackend backend, List<String> args) =>
    backend.runQuery(args, const Duration(seconds: 30));

/// 登记的音频文件必须全部还在（少一个文件，`audioFileIndex` 就全错位，导出的
/// 章节会挂在别的文件上，BUG-6019）；与播放同一口径，只认存下来的文件列表。
Future<List<String>> _audioFiles(Audiobook audiobook) async {
  final AudiobookPlaybackFiles files = await resolveAudiobookPlaybackFiles(
    audioPaths: audiobook.audioPaths,
  );
  if (files.isEmpty) {
    throw const AudiobookExportFailure('export_failed', 'no audio files');
  }
  final List<File>? complete = files.completeFiles;
  if (complete == null) {
    throw AudiobookExportFailure(
      'export_failed',
      'audio file missing: '
          '${p.basename(files.slots[files.missingIndices.first].path)}',
    );
  }
  return <String>[for (final File f in complete) f.path];
}

/// 选 M4B 封面：书库封面图优先（[libraryCover]，已过 [_usableCover] 与 image2
/// 检查）；没有就用第一个音频文件自带的封面流（[firstAudioCoverStream]，纯转录有声书
/// 的封面只在源音频里）；都没有返回 null。
AudiobookExportCover? pickAudiobookExportCover({
  required String? libraryCover,
  required String firstAudioPath,
  required int? firstAudioCoverStream,
}) {
  if (libraryCover != null) return AudiobookExportCover.image(libraryCover);
  if (firstAudioCoverStream != null) {
    return AudiobookExportCover.embedded(firstAudioPath, firstAudioCoverStream);
  }
  return null;
}

/// 能直接 `-c copy` 进 mp4 当封面的图片（JPEG / PNG）。
String? _usableCover(String? coverPath) {
  if (coverPath == null || coverPath.isEmpty) return null;
  final String ext = p.extension(coverPath).toLowerCase();
  if (ext != '.jpg' && ext != '.jpeg' && ext != '.png') return null;
  return File(coverPath).existsSync() ? coverPath : null;
}
