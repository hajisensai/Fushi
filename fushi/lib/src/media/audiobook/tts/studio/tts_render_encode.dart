/// 「制作有声书」的分章与编码：章节分组、ffconcat 清单、cue 时间轴、续跑用的章清单
/// sidecar，以及一章逐句音频 → 一个 m4a 的 ffmpeg 调用。
///
/// 除 [encodeTtsChapterAudio] 外都是纯函数，单测直接覆盖。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_engine/media/audiobook/audiobook_chapter_manifest.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:fushi_engine/media/video/ffmpeg_watched_run.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_cast_timing.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_audio_cache.dart';
import 'package:fushi_engine/tts/tts_direction.dart';
import 'package:fushi_engine/tts/tts_silence.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';

/// 成品里的一章 = 一个音频文件。
class TtsRenderChapter {
  const TtsRenderChapter({
    required this.fileIndex,
    required this.section,
    required this.planIndices,
  });

  /// 本次任务里的章序（进度显示用；入库时成品里的下标由合并结果重排，见
  /// `tts_chapter_set.dart`）。
  final int fileIndex;

  /// EPUB spine 下标。
  final int section;

  /// 本章各句在整书计划里的下标（计划顺序）。
  final List<int> planIndices;

  /// 工作目录 / 持久目录里的文件名主干：按 spine 下标命名（[ttsChapterFileStem]），
  /// 与这次任务选了哪几章无关。
  String get stem => ttsChapterFileStem(section);
}

/// 一章成品的文件名主干：`tts_s` + 四位补零的 spine 下标（`tts_s0003`）。
///
/// 章的身份是 spine 下标，不是它在某次任务里的位置：只做部分章、之后再做别的章时，
/// 同一章永远落在同一个名字上（沿用、合并都按章认）。补零让纯字典序与自然排序
/// （`compareAudioFilePath`：同步打包、批量制卡、旧目录模式都按文件名重排）都等于
/// spine 顺序；超过 9999 的下标自然排序仍按数值比。
String ttsChapterFileStem(int section) =>
    'tts_s${section.toString().padLeft(4, '0')}';

/// 旧版按任务内位置命名的主干（`tts_000`）：只用来认旧成品，新成品不再这样命名。
final RegExp kTtsLegacyChapterStem = RegExp(r'^tts_\d+$');

/// [stem] 是不是一章成品的主干（新的按章命名或旧的按位置命名）。
bool isTtsChapterStem(String stem) =>
    RegExp(r'^tts_s\d+$').hasMatch(stem) ||
    kTtsLegacyChapterStem.hasMatch(stem);

/// 计划 → 按章分组（保持计划顺序）。[sections] 为空 = 全书，否则只留这些章。
List<TtsRenderChapter> groupTtsRenderChapters(
  List<TtsPlanSentence> sentences, {
  Set<int> sections = const <int>{},
}) {
  final List<TtsRenderChapter> chapters = <TtsRenderChapter>[];
  int? currentSection;
  List<int> current = <int>[];
  void flush() {
    if (current.isEmpty || currentSection == null) return;
    chapters.add(
      TtsRenderChapter(
        fileIndex: chapters.length,
        section: currentSection,
        planIndices: List<int>.unmodifiable(current),
      ),
    );
    current = <int>[];
  }

  for (int i = 0; i < sentences.length; i++) {
    final int section = sentences[i].section;
    if (sections.isNotEmpty && !sections.contains(section)) continue;
    if (section != currentSection) {
      flush();
      currentSection = section;
    }
    current.add(i);
  }
  flush();
  return chapters;
}

/// concat demuxer 清单。每个文件带 `duration`：demuxer 用它（而不是自己探测的时长）
/// 推下一个文件的时间戳起点，配合编码端的 `aresample=async` 让成品时间轴与按缓存时长
/// 累加出来的 cue 时间轴一致（MP3 的编码延迟 / 帧填充不会逐句累积成漂移）。
///
/// 路径转正斜杠、按 concat 的单引号规则转义（`'` → `'\''`），配 `-safe 0` 使用。
/// 不在末尾重复最后一个文件（那是图片序列的写法，音频会多出一段）。
String buildTtsConcatList(List<({String path, int durationMs})> entries) {
  String quote(String path) {
    final String normalized = path.replaceAll('\\', '/');
    return "'${normalized.replaceAll("'", r"'\''")}'";
  }

  final StringBuffer buffer = StringBuffer('ffconcat version 1.0\n');
  for (final ({String path, int durationMs}) entry in entries) {
    buffer
      ..writeln('file ${quote(entry.path)}')
      ..writeln('duration ${(entry.durationMs / 1000).toStringAsFixed(3)}');
  }
  return buffer.toString();
}

/// 一句实际下发的演出参数：种子按选角表（单句重生成写下的 → 作品默认
/// [TtsCast.defaultSeed]），语气（情绪 + 强度、语气说明、语速 / 音高 / 音量偏移）取
/// 这句的标注行，再去掉引擎 [support] 不支持的字段（情绪按需折成偏移；缓存键只含生效
/// 的字段，见 [TtsDirection.cacheIdentity]）。
TtsDirection ttsSentenceDirection({
  required TtsDirectionSupport support,
  required TtsCast cast,
  required TtsPlanSentence sentence,
}) {
  final int seed = cast.seedFor(sentence.section, sentence.matchStart);
  final TtsCastLine? line =
      cast.lines[ttsLineKey(sentence.section, sentence.matchStart)];
  return effectiveTtsDirection(
    support,
    line == null
        ? TtsDirection(seed: seed)
        : TtsDirection.fromLine(line.direction, seed: seed),
  );
}

/// 一句在合成缓存里的键：声音身份 + 实际生效的演出（[ttsSentenceDirection]）+ 念的
/// 文字。制作（`tts_render_runner.dart`）与补回未配音句（`tts_unvoiced_backfill.dart`）
/// 必须同一口径——补回写进缓存的音频要被随后的制作任务按同一个键命中，否则补回白做、
/// 制作时又按原样重合成一遍。
String ttsSentenceCacheKey({
  required Map<String, Object?> voiceIdentity,
  required TtsDirection direction,
  required String text,
}) => TtsAudioCache.keyFor(<String, Object?>{
  ...voiceIdentity,
  ...direction.cacheIdentity,
}, text);

/// 一章各处的停顿（毫秒），长度 = 句数 + 1：`[0]` 章首、`[k]`（1 ≤ k < n）第 k-1
/// 句之后、`[n]` 章尾。
///
/// 这章跑过选角标注（[TtsCast.directsSection]）时按演出稿算：转场基础值 + 一拍，
/// 段落 / 场景停顿取预设（[ttsCastChapterGapsMs]，与漫画共用转场判定）；否则（或没给
/// [cast]）句间停顿只按计划的段落 / 场景边界取 [TtsPausePreset.afterSentence]。
List<int> ttsChapterGapsMs({
  required List<TtsPlanSentence> sentences,
  required TtsRenderChapter chapter,
  required TtsPausePreset preset,
  TtsCast? cast,
}) => ttsCastChapterGapsMs(
  sentences: <TtsTimedSentence>[
    for (final int i in chapter.planIndices)
      (
        endsParagraph: sentences[i].endsParagraph,
        sceneBreakAfter: sentences[i].sceneBreakAfter,
        line: cast
            ?.lines[ttsLineKey(sentences[i].section, sentences[i].matchStart)],
      ),
  ],
  preset: preset,
  directed: cast?.directsSection(chapter.section) ?? false,
);

/// 一章成品的总时长：句音频 + 全部停顿。
int ttsChapterFileDurationMs(List<int> durationsMs, List<int> gapsMs) {
  int total = 0;
  for (final int d in durationsMs) {
    total += d;
  }
  for (final int g in gapsMs) {
    total += g;
  }
  return total;
}

/// 句音频之间插入静音：[gapsMs] 为 0 的位置不插。[silenceFor] 给出某个时长的静音
/// 文件路径。
List<({String path, int durationMs})> interleaveTtsPauses({
  required List<({String path, int durationMs})> sentences,
  required List<int> gapsMs,
  required String Function(int ms) silenceFor,
}) {
  if (gapsMs.length != sentences.length + 1) {
    throw ArgumentError.value(gapsMs.length, 'gapsMs');
  }
  final List<({String path, int durationMs})> out =
      <({String path, int durationMs})>[];
  void gap(int ms) {
    if (ms > 0) out.add((path: silenceFor(ms), durationMs: ms));
  }

  for (int k = 0; k < sentences.length; k++) {
    gap(gapsMs[k]);
    out.add(sentences[k]);
  }
  gap(gapsMs[sentences.length]);
  return out;
}

/// 工作目录里按（时长, 采样率, 声道）缓存的静音文件（同步写：一章最多几种时长）。
String ttsSilenceFile(
  Directory dir, {
  required int ms,
  required int sampleRate,
  required int channels,
}) {
  final File f = File(
    p.join(dir.path, 'silence_${ms}_${sampleRate}_$channels.wav'),
  );
  if (!f.existsSync()) {
    dir.createSync(recursive: true);
    final File part = File('${f.path}.part');
    part.writeAsBytesSync(
      buildTtsSilenceWav(ms: ms, sampleRate: sampleRate, channels: channels),
      flush: true,
    );
    part.renameSync(f.path);
  }
  return f.path;
}

/// 一章的 cue（时间相对本章文件）。[durationsMs] 与 [TtsRenderChapter.planIndices]
/// 一一对应；[gapsMs]（见 [ttsChapterGapsMs]）给出章首 / 句间 / 章尾的停顿，cue 只
/// 覆盖句音频本身，不含停顿。省略 = 首尾相接无停顿。[timings] 是各句的逐字时间（没有的句子
/// 为 null，见 [TtsChapterManifest.timings]）。
List<AudioCue> buildTtsChapterCues({
  required String bookKey,
  required List<TtsPlanSentence> sentences,
  required TtsRenderChapter chapter,
  required List<int> durationsMs,
  List<int>? gapsMs,
  List<CueTokenTiming?>? timings,
}) {
  if (durationsMs.length != chapter.planIndices.length) {
    throw ArgumentError.value(
      durationsMs.length,
      'durationsMs',
      'expected ${chapter.planIndices.length} durations',
    );
  }
  if (gapsMs != null && gapsMs.length != durationsMs.length + 1) {
    throw ArgumentError.value(gapsMs.length, 'gapsMs');
  }
  if (timings != null && timings.length != durationsMs.length) {
    throw ArgumentError.value(timings.length, 'timings');
  }
  final List<AudioCue> cues = <AudioCue>[];
  int cursor = gapsMs?[0] ?? 0;
  for (int k = 0; k < chapter.planIndices.length; k++) {
    final int index = chapter.planIndices[k];
    final TtsPlanSentence s = sentences[index];
    final int end = cursor + durationsMs[k];
    cues.add(
      AudioCue()
        ..bookKey = bookKey
        ..chapterHref = s.href
        ..sentenceIndex = index
        ..text = s.text
        ..textFragmentId = SubtitleRematchCodec.encodeHit(
          sectionIndex: s.section,
          normCharStart: s.matchStart,
          normCharEnd: s.matchEnd,
        )
        ..startMs = cursor
        ..endMs = end
        ..tokenTiming = timings?[k]
        ..audioFileIndex = chapter.fileIndex,
    );
    cursor = end + (gapsMs?[k + 1] ?? 0);
  }
  return cues;
}

/// 逐文件 cue → 单时间轴副本（写 SRT / 导出用；文件 i 的起点 = 前面各文件时长之和）。
/// [fileDurationsMs] 给了就按真实文件时长（含章尾静音）；省略时取各文件 cue 的最大
/// `endMs`（[audiobookFileDurationsFromCues]，没有尾部静音时二者一致）。
List<AudioCue> ttsCuesOnSingleTimeline(
  List<AudioCue> perFileCues, {
  List<int>? fileDurationsMs,
}) {
  final List<int> durations =
      fileDurationsMs ?? audiobookFileDurationsFromCues(perFileCues);
  final List<int> offsets = List<int>.filled(durations.length, 0);
  for (int i = 1; i < durations.length; i++) {
    offsets[i] = offsets[i - 1] + durations[i - 1];
  }
  return <AudioCue>[
    for (final AudioCue c in perFileCues)
      AudioCue()
        ..bookKey = c.bookKey
        ..chapterHref = c.chapterHref
        ..sentenceIndex = c.sentenceIndex
        ..text = c.text
        ..textFragmentId = c.textFragmentId
        ..startMs = c.startMs + offsets[c.audioFileIndex]
        ..endMs = c.endMs + offsets[c.audioFileIndex]
        ..tokenTiming = c.tokenTiming
        ..audioFileIndex = 0,
  ];
}

/// 已编码一章的 sidecar：按序的缓存键 + 每句时长 + 停顿预设 + 实际插的停顿 + 是否
/// 做了响度归一化。全部一致才算同一章（续跑跳过重编码与重合成——缓存里的逐句音频
/// 这时可能早被淘汰了，时长只能从这里取）；换停顿预设 / 响度开关、或演出稿改了
/// 停顿（类型 / 一拍 / 说话人）都会重编码——cue 时间轴按本次算的停顿累加，成品里的
/// 静音必须是同一份。
///
/// 另带三项不参与「是不是同一章」判断的记录（旧版本解码时忽略多出的字段，版本号
/// 不变）：[presetId] = 编这章的任务默认声音（补回未配音句时按章取，而不是取最近
/// 一个任务的），[verification] = 这章入库时的语音识别校对结果（合并后的有声书按章
/// 汇总 health），[timings] = 各句的逐字时间（沿用这章时不重新合成，时间只能从这里取）。
class TtsChapterManifest {
  const TtsChapterManifest({
    required this.section,
    required this.keys,
    required this.durationsMs,
    required this.pausePreset,
    required this.loudnorm,
    this.opus = false,
    this.gapsMs,
    this.presetId,
    this.verification,
    this.timings,
  });

  static const int _version = 2;

  final int section;
  final List<String> keys;
  final List<int> durationsMs;

  /// [TtsPausePreset.name]。
  final String pausePreset;
  final bool loudnorm;

  /// 供补录沿用实际编码，不参与时效判断。改变编码偏好不会让旧章节过期。
  final bool opus;

  /// 编码时实际插的停顿（[ttsChapterGapsMs]）；null = 旧 sidecar（那时停顿只由
  /// 预设决定）。
  final List<int>? gapsMs;

  /// 编这章的任务默认声音（预设 id）；null = 旧 sidecar。
  final String? presetId;

  /// 入库时这章的校对结果；null = 没校对过（或旧 sidecar）。
  final TtsChapterVerification? verification;

  /// 各句的逐字时间，与 [keys] 一一对应（引擎没给、也没经语音识别补上的句子为 null）；
  /// 整份 null = 一句都没有，或旧 sidecar。
  final List<CueTokenTiming?>? timings;

  /// 这章成品文件的总时长（句音频 + 停顿）；旧 sidecar 没记停顿时为 null。
  int? get fileDurationMs {
    final List<int>? gaps = gapsMs;
    return gaps == null ? null : ttsChapterFileDurationMs(durationsMs, gaps);
  }

  TtsChapterManifest withVerification(TtsChapterVerification? verification) =>
      _with(verification: verification, timings: timings);

  /// 换上各句的逐字时间；一句都没有时记 null。
  TtsChapterManifest withTimings(List<CueTokenTiming?> timings) => _with(
    verification: verification,
    timings: timings.any((CueTokenTiming? t) => t != null) ? timings : null,
  );

  TtsChapterManifest _with({
    required TtsChapterVerification? verification,
    required List<CueTokenTiming?>? timings,
  }) => TtsChapterManifest(
    section: section,
    keys: keys,
    durationsMs: durationsMs,
    pausePreset: pausePreset,
    loudnorm: loudnorm,
    opus: opus,
    gapsMs: gapsMs,
    presetId: presetId,
    verification: verification,
    timings: timings,
  );

  /// [gapsMs] 是这次要插的停顿；[legacyGapsMs] 是只按预设算的停顿，用来认旧 sidecar
  /// （它没记停顿，编码时插的就是这一份）。
  bool matches(
    int section,
    List<String> keys, {
    required String pausePreset,
    required bool loudnorm,
    required List<int> gapsMs,
    List<int>? legacyGapsMs,
  }) {
    if (section != this.section ||
        keys.length != this.keys.length ||
        pausePreset != this.pausePreset ||
        loudnorm != this.loudnorm) {
      return false;
    }
    for (int i = 0; i < keys.length; i++) {
      if (keys[i] != this.keys[i]) return false;
    }
    final List<int>? recorded = this.gapsMs ?? legacyGapsMs;
    if (recorded == null || recorded.length != gapsMs.length) return false;
    for (int i = 0; i < gapsMs.length; i++) {
      if (recorded[i] != gapsMs[i]) return false;
    }
    return true;
  }

  String encode() => jsonEncode(<String, Object?>{
    'v': _version,
    'section': section,
    'keys': keys,
    'durationsMs': durationsMs,
    'pause': pausePreset,
    'loudnorm': loudnorm,
    if (opus) 'opus': true,
    if (gapsMs != null) 'gaps': gapsMs,
    if (presetId != null) 'preset': presetId,
    if (verification != null) 'asr': verification!.toJson(),
    if (timings != null)
      'timings': <String?>[
        for (final CueTokenTiming? t in timings!) t?.toJson(),
      ],
  });

  /// 解析失败 / 版本不符 / 长度不一致返回 null（调用方当作没编码过）。
  static TtsChapterManifest? decode(String raw) {
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (json is! Map) return null;
    final Object? v = json['v'], section = json['section'];
    final Object? keys = json['keys'], durations = json['durationsMs'];
    final Object? pause = json['pause'], loudnorm = json['loudnorm'];
    if (v != _version ||
        section is! int ||
        keys is! List ||
        durations is! List ||
        pause is! String ||
        loudnorm is! bool) {
      return null;
    }
    final List<String> k = <String>[
      for (final Object? e in keys)
        if (e is String) e,
    ];
    final List<int> d = <int>[
      for (final Object? e in durations)
        if (e is int && e > 0) e,
    ];
    if (k.length != keys.length || d.length != durations.length) return null;
    if (k.length != d.length) return null;
    final Object? gaps = json['gaps'];
    List<int>? g;
    if (gaps != null) {
      if (gaps is! List) return null;
      g = <int>[
        for (final Object? e in gaps)
          if (e is int && e >= 0) e,
      ];
      if (g.length != gaps.length || g.length != k.length + 1) return null;
    }
    final Object? preset = json['preset'];
    // 逐字时间是派生数据：坏了按没有处理，不让整章作废重编。
    final Object? timings = json['timings'];
    return TtsChapterManifest(
      section: section,
      keys: k,
      durationsMs: d,
      pausePreset: pause,
      loudnorm: loudnorm,
      opus: json['opus'] == true,
      gapsMs: g,
      presetId: preset is String && preset.isNotEmpty ? preset : null,
      verification: TtsChapterVerification.fromJson(json['asr']),
      timings: timings is List && timings.length == k.length
          ? <CueTokenTiming?>[
              for (final Object? t in timings)
                CueTokenTiming.tryParseJson(t is String ? t : null),
            ]
          : null,
    );
  }
}

/// 一章入库时的语音识别校对结果：[checked] = 这章的句数（占位 / 纯标点句也算，
/// 与以前整本 health 同一口径），[flagged] = 被标出的句数。
class TtsChapterVerification {
  const TtsChapterVerification({required this.checked, required this.flagged});

  final int checked;
  final int flagged;

  Map<String, Object?> toJson() => <String, Object?>{
    'n': checked,
    'flagged': flagged,
  };

  static TtsChapterVerification? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? n = raw['n'], flagged = raw['flagged'];
    if (n is! int || flagged is! int || n < 0 || flagged < 0 || flagged > n) {
      return null;
    }
    return TtsChapterVerification(checked: n, flagged: flagged);
  }
}

/// 已入库成品里一章的清单 sidecar 后缀（持久目录里与 `<stem>.m4a` 同名）。
const String kTtsPersistedManifestSuffix = kAudiobookChapterManifestSuffix;

/// 任务工作目录里一章清单的后缀（`<stem>.json`）。
const String kTtsWorkManifestSuffix = '.json';

/// 成品统一的采样率 / 声道。每章都一样，导出 M4B 时才能 `-c copy` 直接拼（多声优
/// 时各章的中间采样率可能不同）；44.1 kHz 单声道也是 ACX 接受的有声书格式。
const int kTtsOutputSampleRate = 44100;

/// 单遍响度归一化（ACX 口径：RMS −23..−18 dB、峰值 ≤ −3 dB）。
const String kTtsLoudnormFilter = 'loudnorm=I=-19:TP=-3:LRA=11';

/// 编码滤镜链：先按清单时间戳补静音 / 丢样本（`aresample=async`，成品时间轴贴住
/// [buildTtsConcatList] 的 `duration`），可选 loudnorm（它内部重采样到 192 kHz），
/// 最后按目标编码重采样，AAC 用 [kTtsOutputSampleRate]，Opus 用 48 kHz。
String buildTtsChapterFilter({required bool loudnorm, bool opus = false}) =>
    <String>[
      'aresample=async=1:min_hard_comp=0.010:first_pts=0',
      if (loudnorm) kTtsLoudnormFilter,
      'aresample=${opus ? 48000 : kTtsOutputSampleRate}',
    ].join(',');

/// `ffmpeg -filters` 的输出里有没有某个滤镜（行形如 ` ... loudnorm   A->A  …`）。
bool ffmpegFiltersListHas(String filtersOutput, String filter) => RegExp(
  '(^|\\s)${RegExp.escape(filter)}\\s',
  multiLine: true,
).hasMatch(filtersOutput);

/// 本机 ffmpeg 有没有 loudnorm（桌面捆绑的精简版可能没编进去）。制作流程据此决定实际
/// 做不做响度归一化（记进章清单），制作台据此判断已有的章是否还是最新的。
Future<bool> ttsFfmpegHasLoudnorm(FfmpegBackend backend) async {
  final FfmpegRunResult result = await backend.runQuery(const <String>[
    '-hide_banner',
    '-filters',
  ], const Duration(seconds: 20));
  return result.isSuccess && ffmpegFiltersListHas(result.output, 'loudnorm');
}

/// 一章编码的 ffmpeg 参数。旧桌面 ffmpeg-min 没有 ipod 封装器，`.m4a` 显式
/// `-f mp4`（统一 FFmpeg 已含 ipod；该写法也兼容 Linux 系统 ffmpeg / 用户指定的外部 ffmpeg，保留）。
List<String> buildTtsChapterEncodeArgs({
  required String listPath,
  required String outputPath,
  bool loudnorm = false,
  bool opus = false,
}) => <String>[
  '-y',
  '-f',
  'concat',
  '-safe',
  '0',
  '-i',
  listPath,
  '-vn',
  '-af',
  buildTtsChapterFilter(loudnorm: loudnorm, opus: opus),
  '-ac',
  '1',
  '-c:a',
  opus ? 'libopus' : 'aac',
  '-b:a',
  opus ? '48k' : '96k',
  '-f',
  'mp4',
  outputPath,
];

/// 一章编码没进度多久算卡死。
const Duration kTtsEncodeStallTimeout = Duration(seconds: 90);

/// 把 [entries] 编码成 [outputPath]（先写同目录临时文件，成功后改名）。
///
/// 取消抛 [TtsRenderCancelled]；失败抛 `TtsRenderFailure('encode_failed')`，
/// 失败摘要（退出码 + stderr 摘要）先交给 [onFailure] 记日志。
Future<void> encodeTtsChapterAudio({
  required FfmpegBackend backend,
  required List<({String path, int durationMs})> entries,
  required String outputPath,
  required TtsRenderCancelToken cancel,
  required void Function(String summary) onFailure,
  bool loudnorm = false,
  bool opus = false,
}) async {
  cancel.throwIfCancelled();
  final String listPath = p.setExtension(outputPath, '.ffconcat');
  final String partPath = '${p.withoutExtension(outputPath)}.part.m4a';
  final File list = File(listPath);
  final File part = File(partPath);
  await list.parent.create(recursive: true);
  await list.writeAsString(buildTtsConcatList(entries), flush: true);

  final Completer<void> cancelled = Completer<void>();
  cancel.onCancel(() {
    if (!cancelled.isCompleted) cancelled.complete();
  });
  final List<String> args = buildTtsChapterEncodeArgs(
    listPath: listPath,
    outputPath: partPath,
    opus: opus,
    loudnorm: loudnorm,
  );
  int totalMs = 0;
  for (final ({String path, int durationMs}) e in entries) {
    totalMs += e.durationMs;
  }
  try {
    final FfmpegRunResult result = switch (backend) {
      final FfmpegWatchedRunner watched => await watched.runWatched(
        args,
        FfmpegWatch(
          stallTimeout: kTtsEncodeStallTimeout,
          cancel: cancelled.future,
        ),
      ),
      // 不支持观察式运行的后端（测试替身 / 未知后端）：按时长给总预算。
      final FfmpegBackend plain => await plain.run(
        args,
        kTtsEncodeStallTimeout + Duration(milliseconds: totalMs ~/ 2),
      ),
    };
    cancel.throwIfCancelled();
    if (!result.isSuccess || !await part.exists() || await part.length() == 0) {
      onFailure(result.failureSummary);
      throw const TtsRenderFailure('encode_failed');
    }
    final File out = File(outputPath);
    if (await out.exists()) await out.delete();
    await part.rename(outputPath);
  } finally {
    if (await part.exists()) await part.delete();
    if (await list.exists()) await list.delete();
  }
}
