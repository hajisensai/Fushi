/// 语音转录稿的可选 LLM 校对：按块把文本交给大模型修错字、补标点，
/// **绝不改变 cue 数量与时间轴**。
///
/// 与视频字幕管线的 S3（`subtitle_proofreader.dart`）的区别都是有意的：
/// - 通用语言（不限日语），只修明显误识别与缺失标点；
/// - **不许删行**：转录产物 `transcript.srt` 与逐 token sidecar
///   `transcript.tokens.jsonl` 按行号一一配对，行数一变下游
///   （`attachAsrCueTokenTiming`）一条都不挂；
/// - 回复不合格（不是 JSON / id 集合不符 / 值不是字符串或为空）**整批放弃、保持原文**，
///   不重试；只有请求本身失败才让整次运行失败。已经答完的批记在
///   [kAsrProofreadPartialFileName]，用户处理后重跑只问剩下的（与视频管线「暂停、
///   缓存保留」同一口径）。
///
/// 文件级入口 [proofreadAsrTranscriptFile] 在同目录留原稿备份
/// （[kAsrRawTranscriptFileName] / [kAsrRawCueTokensFileName]），重跑总从原稿出发，
/// [restoreAsrTranscriptOriginal] 可还原。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:fushi_asr_core/asr_core.dart'
    show
        AsrCue,
        AsrCueTokenTiming,
        AsrJobFiles,
        parseAsrCueTokenTimings,
        serializeAsrCueTokens,
        serializeAsrCuesToSrt;
import 'package:fushi_engine/asr/asr_transcript_write_lock.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/file_set_commit.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/ai/ai_chat_client.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/ai_text_completer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_frame_reference.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_pipeline_cancel.dart';
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show writeBytesAtomically;
import 'package:path/path.dart' as p;

/// 原稿 SRT 备份（与 `transcript.srt` 同目录）。只在不存在时写，保住最初的原稿。
const String kAsrRawTranscriptFileName = 'transcript.raw.srt';

/// 原稿逐 token sidecar 备份（与 `transcript.tokens.jsonl` 同目录）。
const String kAsrRawCueTokensFileName = 'transcript.tokens.raw.jsonl';

/// 没跑完的校对已经答完的批（与 `transcript.srt` 同目录，[AsrProofreadPartialStore]）。
/// 整份校对成功写回后删掉。
const String kAsrProofreadPartialFileName =
    'transcript.proofread.partial.jsonl';

/// 转录稿、逐 token sidecar 与视频选着的拷贝一次提交的日志（与 `transcript.srt` 同目录，
/// [FileSetCommit]），平时不存在。
const String kAsrTranscriptCommitFileName = 'transcript.commit.json';

/// 一批校对的行数。回复按批判定、整批采用或整批放弃。
const int kAsrProofreadBatchSize = 40;

/// [asrCueWithProofreadText] 做字符级 LCS 的单边长度上限；超过直接线性分配。
const int kAsrProofreadLcsMaxChars = 2000;

/// 提示词里本批目标行那一段的标题行（下一行是 `{"<id>": "<原文>", ...}`）。
const String kAsrProofreadTargetHeader =
    'Lines to proofread (return every id):';

/// 提示词里只读上下文段的标题行（前 / 后）。
const String kAsrProofreadContextBeforeHeader =
    'Read-only context before (do not return these ids):';
const String kAsrProofreadContextAfterHeader =
    'Read-only context after (do not return these ids):';

/// 批正文里画面清单的标题（[AsrTranscriptProofreader.frames] 开着时才有）。
const String kAsrProofreadFramesHeader =
    'Attached video frames, in order (time into the recording):';

/// 校对规则（[AiTextCompleter.complete] 的 `stablePrefix`：同一次运行各批逐字相同）。
/// [withFrames] = 这次校对带画面参考（转录的是视频）：多一条画面规则；不带时与改版前
/// 逐字相同。
String buildAsrProofreadStablePrefix({
  String? languageTag,
  bool withFrames = false,
}) {
  final StringBuffer sb = StringBuffer()
    ..writeln(
      'You are proofreading a speech-recognition (ASR) dictation transcript. '
      'Each line is one subtitle cue that is timed to the audio.',
    );
  if (languageTag != null && languageTag.trim().isNotEmpty) {
    sb.writeln('The transcript language is "${languageTag.trim()}".');
  }
  sb
    ..writeln('Rules:')
    ..writeln(
      '1. Only fix obvious misrecognitions (wrong homophones, garbled or '
      'truncated words, wrong word boundaries) and add missing punctuation, '
      'especially sentence-final punctuation.',
    )
    ..writeln(
      '2. Do not translate, paraphrase, summarize or polish the style. Keep '
      'fillers, hesitations, repetitions and dialect as spoken.',
    )
    ..writeln(
      '3. Never merge, split, add, remove or reorder lines. Each id maps to '
      'exactly its original line; when a sentence continues onto the next '
      'line, keep each part on its own line.',
    )
    ..writeln('4. If you are not sure, keep the original text unchanged.')
    ..writeln(
      '5. Read-only context lines are only for understanding; do not return '
      'them.',
    );
  if (withFrames) {
    sb.writeln(
      '6. The attached images are frames of the video at the times listed '
      'under "$kAsrProofreadFramesHeader". Use on-screen text (captions, '
      'signs, letters, device screens, name tags), the people speaking and '
      'the scene only as clues for names, terms and homophones. Never add '
      'on-screen text as spoken lines, and do not write anything you cannot '
      'hear in the line.',
    );
  }
  sb.write(
    'Output only a JSON object {"<id>": "<corrected text>", ...} that '
    'contains exactly every id listed under "$kAsrProofreadTargetHeader" '
    'and no other id. No explanations, no code fences.',
  );
  return sb.toString();
}

/// 本批内容（[AiTextCompleter.complete] 的 `prompt`）：前后只读上下文 + 目标行，
/// 每段一行 JSON 对象（id = cue 在整份稿里的下标）。
String buildAsrProofreadBatchBody({
  required List<AsrCue> cues,
  required List<int> targets,
  required List<int> contextBefore,
  required List<int> contextAfter,
  List<int> frameTimesMs = const <int>[],
  SettingMap settings = SettingMap.empty,
}) {
  String section(List<int> ids) => jsonEncode(<String, String>{
    for (final int i in ids) '$i': settings.mask(cues[i].text),
  });
  final StringBuffer sb = StringBuffer();
  if (contextBefore.isNotEmpty) {
    sb
      ..writeln(kAsrProofreadContextBeforeHeader)
      ..writeln(section(contextBefore));
  }
  sb
    ..writeln(kAsrProofreadTargetHeader)
    ..write(section(targets));
  if (contextAfter.isNotEmpty) {
    sb
      ..writeln()
      ..writeln(kAsrProofreadContextAfterHeader)
      ..write(section(contextAfter));
  }
  if (frameTimesMs.isNotEmpty) {
    sb
      ..writeln()
      ..write(kAsrProofreadFramesHeader);
    for (int k = 0; k < frameTimesMs.length; k++) {
      final int ms = frameTimesMs[k];
      final String minutes = '${ms ~/ 60000}'.padLeft(2, '0');
      final String seconds = ((ms % 60000) / 1000)
          .toStringAsFixed(2)
          .padLeft(5, '0');
      sb
        ..writeln()
        ..write('image ${k + 1}: $minutes:$seconds');
    }
  }
  return sb.toString();
}

/// 一次校对的结果与统计。
class AsrTranscriptProofreadOutcome {
  const AsrTranscriptProofreadOutcome({
    required this.cues,
    required this.totalBatches,
    required this.appliedBatches,
    required this.skippedBatches,
    required this.changedCues,
    required this.usage,
  });

  /// 校对后的 cue：长度恒等于输入，起止时间与 audioFileIndex 逐条不变。
  final List<AsrCue> cues;
  final int totalBatches;

  /// 回复合格、已应用的批数（含没有可校对行、无需请求的批）。
  final int appliedBatches;

  /// 回复不合格、整批保持原文的批数。
  final int skippedBatches;

  /// 文本有变化的 cue 数。
  final int changedCues;
  final SubtitleAiUsageTally usage;
}

/// 一批回复的判定。
sealed class AsrProofreadBatchVerdict {
  const AsrProofreadBatchVerdict();
}

final class AsrProofreadBatchApplied extends AsrProofreadBatchVerdict {
  const AsrProofreadBatchApplied(this.fix);
  final Map<int, String> fix;
}

final class AsrProofreadBatchSkipped extends AsrProofreadBatchVerdict {
  const AsrProofreadBatchSkipped(this.reason);

  /// 脱敏短码（不含回复原文与 id）。
  final String reason;
}

/// 没跑完的一次校对里已经付过费、回复合格的批：一行一条 `{"key": …, "reply": …}`。
///
/// 请求失败（额度用尽、断网、连续把输出额度想光）或取消都让整次运行停下、字幕不动；
/// 不留下这些回复的话，前面几十批的费用就白花了，重跑还得从头再付一遍。
///
/// [keyOf] 是这一批完整提示词的摘要：稿子、批大小、规则、换词表、画面时刻任一变了就
/// 对不上，自然重问；提供商 / 模型不进键——额度用尽后换一家接着校对正是要续的场景。
class AsrProofreadPartialStore {
  AsrProofreadPartialStore(this.file) : _replies = _read(file);

  final File file;
  final Map<String, String> _replies;

  static String keyOf(String stablePrefix, String body) => sha256
      .convert(utf8.encode(joinAiTextPrompt(stablePrefix, body)))
      .toString();

  String? replyFor(String key) => _replies[key];

  /// 记下一批合格的回复。每条前后各一个换行：上一次写到一半被杀也只坏那一条。
  Future<void> add(String key, String reply) async {
    _replies[key] = reply;
    await file.writeAsString(
      '\n${jsonEncode(<String, String>{'key': key, 'reply': reply})}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  /// 整份校对已写回，这些回复用不着了。
  Future<void> clear() async {
    _replies.clear();
    if (file.existsSync()) await file.delete();
  }

  static Map<String, String> _read(File file) {
    final Map<String, String> out = <String, String>{};
    if (!file.existsSync()) return out;
    final String source = utf8.decode(
      file.readAsBytesSync(),
      allowMalformed: true,
    );
    for (final String line in const LineSplitter().convert(source)) {
      if (line.isEmpty) continue;
      try {
        final Object? row = jsonDecode(line);
        if (row case {'key': final String key, 'reply': final String reply}) {
          out[key] = reply;
        }
      } on FormatException {
        // 写到一半的一条：当作没有，重问那一批。
      }
    }
    return out;
  }
}

/// 转录稿校对器。无状态，可复用。
class AsrTranscriptProofreader {
  AsrTranscriptProofreader({
    required this.completer,
    this.batchSize = kAsrProofreadBatchSize,
    this.settings,
    this.contextLines = 2,
    this.concurrency = 4,
    this.languageTag,
    this.frames,
    this.log,
  }) : assert(batchSize > 0 && contextLines >= 0 && concurrency > 0);

  final AiTextCompleter completer;
  final SettingMap? settings;
  final int batchSize;
  final int contextLines;

  /// 同时在途的批数（限频由 `AiChatClient` 把关）。app 按提供商传
  /// `AiProviderConfig.batchConcurrency`，与视频字幕校对同一个推算。
  final int concurrency;

  /// 稿子的语言（BCP 47 等）；非空时写进提示词。
  final String? languageTag;

  /// 画面参考（spec `2026-11-11-video-subtitle-ai-reference`）：非 null = 稿子转录自
  /// 这个视频、时间轴就是视频时间，每批附上对应时刻的画面。调用方须先确认提供商
  /// 能收图、用户知情。有声书 / 音乐的稿没有画面，保持 null。
  final SubtitleProofreadFrames? frames;
  final void Function(String message)? log;

  /// 校对 [cues]。回复不合格的批保持原文；请求失败（[SubtitleAiRequestFailure]）
  /// 等在途批结束后原样抛出；取消抛 [SubtitlePipelineCancelled]。[partial] 里已有的
  /// 批不再请求，新答完的批随到随记。
  Future<AsrTranscriptProofreadOutcome> proofread(
    List<AsrCue> cues, {
    AsrProofreadPartialStore? partial,
    SubtitleCancelToken cancel = const SubtitleNeverCancel(),
    void Function(int doneBatches, int totalBatches)? onProgress,
  }) async {
    final SettingMap map = settings ?? await SettingMap.load();
    // 没采用 AI 回复的行也要换词，否则同一份稿里新旧用词混杂；缺回填词在请求之前报出。
    final List<String> texts = <String>[
      for (final AsrCue cue in cues) map.substitute(cue.text),
    ];
    final List<(int, int)> ranges = <(int, int)>[
      for (int lo = 0; lo < cues.length; lo += batchSize)
        (lo, math.min(lo + batchSize, cues.length)),
    ];
    final String prefix = buildAsrProofreadStablePrefix(
      languageTag: languageTag,
      withFrames: frames != null,
    );
    final List<Map<int, String>?> fixes = List<Map<int, String>?>.filled(
      ranges.length,
      null,
    );
    final SubtitleAiUsageTally usage = SubtitleAiUsageTally();
    int next = 0;
    int done = 0;
    int applied = 0;
    int skipped = 0;
    Object? firstError;
    StackTrace? firstStack;

    Future<void> worker() async {
      while (firstError == null && next < ranges.length) {
        final int index = next++;
        try {
          throwIfSubtitleCancelled(cancel);
          final AsrProofreadBatchVerdict verdict = await _batch(
            cues,
            ranges[index],
            map,
            prefix,
            usage,
            partial,
            cancel,
          );
          switch (verdict) {
            case AsrProofreadBatchApplied(:final Map<int, String> fix):
              fixes[index] = fix;
              applied++;
            case AsrProofreadBatchSkipped(:final String reason):
              skipped++;
              log?.call(
                'ASR proofread: batch ${index + 1}/${ranges.length} '
                'kept original text ($reason)',
              );
          }
          onProgress?.call(++done, ranges.length);
        } catch (error, stack) {
          firstError ??= error;
          firstStack ??= stack;
        }
      }
    }

    await Future.wait(<Future<void>>[
      for (int w = 0; w < math.min(concurrency, ranges.length); w++) worker(),
    ]);
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
    throwIfSubtitleCancelled(cancel);

    final List<AsrCue> out = List<AsrCue>.of(cues);
    int changed = 0;
    for (final Map<int, String>? fix in fixes) {
      fix?.forEach((int i, String text) => texts[i] = text);
    }
    for (int i = 0; i < cues.length; i++) {
      if (texts[i] == cues[i].text) continue;
      out[i] = asrCueWithProofreadText(cues[i], texts[i]);
      changed++;
    }
    return AsrTranscriptProofreadOutcome(
      cues: List<AsrCue>.unmodifiable(out),
      totalBatches: ranges.length,
      appliedBatches: applied,
      skippedBatches: skipped,
      changedCues: changed,
      usage: usage,
    );
  }

  Future<AsrProofreadBatchVerdict> _batch(
    List<AsrCue> cues,
    (int, int) range,
    SettingMap map,
    String prefix,
    SubtitleAiUsageTally usage,
    AsrProofreadPartialStore? partial,
    SubtitleCancelToken cancel,
  ) async {
    final (int lo, int hi) = range;
    // 空文本行不送校对（也不会被改）；整批都空就不必请求。
    final List<int> targets = asrProofreadTargets(cues, lo, hi);
    if (targets.isEmpty) return const AsrProofreadBatchApplied(<int, String>{});
    final SubtitleProofreadFrames? frames = this.frames;
    final List<SubtitleReferenceFrame> shots = frames == null
        ? const <SubtitleReferenceFrame>[]
        : await loadSubtitleReferenceFrames(
            frames,
            planReferenceFrameTimes(
              <({int startMs, int endMs, String text})>[
                for (final int i in targets)
                  (
                    startMs: cues[i].startMs,
                    endMs: cues[i].endMs,
                    text: cues[i].text,
                  ),
              ],
              maxFrames: frames.maxFramesPerBatch,
              minGapMs: frames.minGapMs,
            ),
            cancel: cancel,
          );
    final String body = buildAsrProofreadBatchBody(
      cues: cues,
      targets: targets,
      settings: map,
      contextBefore: <int>[
        for (int i = math.max(0, lo - contextLines); i < lo; i++) i,
      ],
      contextAfter: <int>[
        for (int i = hi; i < math.min(cues.length, hi + contextLines); i++) i,
      ],
      frameTimesMs: <int>[for (final SubtitleReferenceFrame s in shots) s.atMs],
    );
    final String stablePrefix = map.isEmpty
        ? prefix
        : '$prefix\n${map.instruction}';
    final String key = AsrProofreadPartialStore.keyOf(stablePrefix, body);
    final String? earlier = partial?.replyFor(key);
    if (earlier != null) {
      return judgeAsrProofreadReply(earlier, cues, targets, map);
    }
    final AiChatCompletion reply = await completer.complete(
      body,
      stablePrefix: stablePrefix,
      images: <AiChatImage>[
        for (final SubtitleReferenceFrame s in shots)
          AiChatImage(bytes: s.bytes, mimeType: 'image/jpeg'),
      ],
    );
    usage.addCall(reply.usage);
    final AsrProofreadBatchVerdict verdict = judgeAsrProofreadReply(
      reply.text,
      cues,
      targets,
      map,
    );
    if (verdict is AsrProofreadBatchApplied) {
      await partial?.add(key, reply.text);
    }
    return verdict;
  }
}

/// 行号 [lo]（含）到 [hi]（不含）里要校对的行：空文本行不送校对，也不会被改。
List<int> asrProofreadTargets(List<AsrCue> cues, int lo, int hi) => <int>[
  for (int i = lo; i < hi; i++)
    if (cues[i].text.trim().isNotEmpty) i,
];

/// 一批回复的判定与换词回填。刚收到的、上次留下的都走这一条：
/// [targets] 是这一批要答的行号，少一行、多一行都整批放弃。
AsrProofreadBatchVerdict judgeAsrProofreadReply(
  String reply,
  List<AsrCue> cues,
  List<int> targets,
  SettingMap map,
) {
  final AsrProofreadBatchVerdict verdict = _validateReply(reply, targets);
  if (verdict is AsrProofreadBatchApplied && !map.isEmpty) {
    // 标记对不上说明这批漏字或串句，与编号对不上同样整批放弃。
    for (final MapEntry<int, String> e in verdict.fix.entries) {
      if (!map.keepsMarkers(map.mask(cues[e.key].text), e.value)) {
        return const AsrProofreadBatchSkipped('setting_marker_mismatch');
      }
    }
    verdict.fix.updateAll((int _, String text) => map.restore(text));
  }
  return verdict;
}

/// 校验一批回复：必须是 JSON 对象、键集合恰好等于 [targets]、值都是非空字符串。
/// 值里的换行换成空格并 trim。不合格返回 [AsrProofreadBatchSkipped]（整批放弃）。
AsrProofreadBatchVerdict _validateReply(String reply, List<int> targets) {
  final Object? decoded = decodeLooseAiJson(reply);
  if (decoded is! Map) {
    return const AsrProofreadBatchSkipped('reply_not_json_object');
  }
  final Set<String> want = <String>{for (final int i in targets) '$i'};
  final Set<String> got = <String>{for (final Object? k in decoded.keys) '$k'};
  if (got.length != decoded.length ||
      got.length != want.length ||
      !got.containsAll(want)) {
    return AsrProofreadBatchSkipped(
      'reply_id_mismatch: expected ${want.length}, got ${got.length}',
    );
  }
  final Map<int, String> fix = <int, String>{};
  for (final MapEntry<Object?, Object?> e in decoded.entries) {
    final Object? v = e.value;
    if (v is! String) {
      return const AsrProofreadBatchSkipped('reply_value_not_string');
    }
    final String text = v.replaceAll(RegExp(r'\r\n|\r|\n'), ' ').trim();
    if (text.isEmpty) {
      return const AsrProofreadBatchSkipped('reply_value_empty');
    }
    fix[int.parse('${e.key}')] = text;
  }
  return AsrProofreadBatchApplied(fix);
}

/// 把 [cue] 的文本换成 [text]，并重建逐 token 时间：新文本按字符（Unicode 码点）
/// 每字一个 token，`tokens.join() == text`，三个列表等长。
///
/// 时间来自旧 token：旧 tokens 拼接串按字符展开（每字继承所属旧 token 的起 / 终
/// 偏移），与新文本做字符级 LCS 对齐；匹配上的字取对应旧字的时间，未匹配的取前一个
/// 已定字的时间（开头未匹配的取其后第一个匹配字的时间）。无任何匹配、旧 cue 没有
/// token、或任一边超过 [kAsrProofreadLcsMaxChars] 字时按 cue 时长线性分配。偏移单调
/// 不降、夹到 `[0, durationMs]`；旧 cue 无终点（`tokenEndOffsetsMs == null`）时新
/// cue 也没有。起止时间与 audioFileIndex 不变。
AsrCue asrCueWithProofreadText(AsrCue cue, String text) {
  final int duration = math.max(0, cue.durationMs);
  final List<String> newChars = <String>[
    for (final int r in text.runes) String.fromCharCode(r),
  ];
  final bool hasEnds = cue.tokenEndOffsetsMs != null;

  // 旧字符串按码点展开，每字继承所属 token 的时间。
  final List<int> oldRunes = <int>[];
  final List<int> oldStarts = <int>[];
  final List<int> oldEnds = <int>[];
  final bool oldTimingUsable =
      cue.tokens.length == cue.tokenOffsetsMs.length &&
      (!hasEnds || cue.tokenEndOffsetsMs!.length == cue.tokens.length);
  if (oldTimingUsable) {
    for (int t = 0; t < cue.tokens.length; t++) {
      for (final int r in cue.tokens[t].runes) {
        oldRunes.add(r);
        oldStarts.add(cue.tokenOffsetsMs[t]);
        oldEnds.add(hasEnds ? cue.tokenEndOffsetsMs![t] : 0);
      }
    }
  }

  final int n = newChars.length;
  final List<int> starts = List<int>.filled(n, 0);
  final List<int> ends = List<int>.filled(n, 0);
  final List<int> newRunes = text.runes.toList(growable: false);
  final List<int>? match =
      oldRunes.isEmpty ||
          n == 0 ||
          oldRunes.length > kAsrProofreadLcsMaxChars ||
          n > kAsrProofreadLcsMaxChars
      ? null
      : _lcsMatch(oldRunes, newRunes);

  if (match == null || match.every((int m) => m < 0)) {
    for (int k = 0; k < n; k++) {
      starts[k] = duration * k ~/ n;
      ends[k] = duration * (k + 1) ~/ n;
    }
  } else {
    final int firstMatched = match.indexWhere((int m) => m >= 0);
    int prevStart = oldStarts[match[firstMatched]];
    int prevEnd = oldEnds[match[firstMatched]];
    for (int k = 0; k < n; k++) {
      final int m = match[k];
      if (m >= 0) {
        prevStart = oldStarts[m];
        prevEnd = oldEnds[m];
      }
      starts[k] = prevStart;
      ends[k] = prevEnd;
    }
  }

  // 夹到 [0, duration] 并单调不降；终点不早于同 token 起点。
  int lastStart = 0;
  int lastEnd = 0;
  for (int k = 0; k < n; k++) {
    final int s = math.max(lastStart, starts[k].clamp(0, duration));
    starts[k] = s;
    lastStart = s;
    if (hasEnds) {
      final int e = math.max(math.max(lastEnd, s), ends[k].clamp(0, duration));
      ends[k] = e;
      lastEnd = e;
    }
  }

  return AsrCue(
    startMs: cue.startMs,
    endMs: cue.endMs,
    text: text,
    audioFileIndex: cue.audioFileIndex,
    tokens: List<String>.unmodifiable(newChars),
    tokenOffsetsMs: List<int>.unmodifiable(starts),
    tokenEndOffsetsMs: hasEnds ? List<int>.unmodifiable(ends) : null,
  );
}

/// 字符级 LCS：返回长度 = [b].length 的数组，`result[j]` = 与 `b[j]` 匹配的 `a`
/// 下标，未匹配为 -1。
List<int> _lcsMatch(List<int> a, List<int> b) {
  final int n = a.length;
  final int m = b.length;
  final int w = m + 1;
  // dp[i][j] = a[i..] 与 b[j..] 的 LCS 长度（后缀表，便于正向回溯）。
  final Uint16List dp = Uint16List((n + 1) * w);
  for (int i = n - 1; i >= 0; i--) {
    for (int j = m - 1; j >= 0; j--) {
      dp[i * w + j] = a[i] == b[j]
          ? dp[(i + 1) * w + j + 1] + 1
          : math.max(dp[(i + 1) * w + j], dp[i * w + j + 1]);
    }
  }
  final List<int> result = List<int>.filled(m, -1);
  int i = 0;
  int j = 0;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      result[j] = i;
      i++;
      j++;
    } else if (dp[(i + 1) * w + j] >= dp[i * w + j + 1]) {
      i++;
    } else {
      j++;
    }
  }
  return result;
}

// ---------------------------------------------------------------------------
// 文件级
// ---------------------------------------------------------------------------

/// 文件级校对结果。
class AsrTranscriptProofreadFileOutcome {
  const AsrTranscriptProofreadFileOutcome({
    required this.result,
    required this.tokenSidecarWritten,
  });

  final AsrTranscriptProofreadOutcome result;

  /// 是否写回了逐 token sidecar（输入有合法 sidecar 时才写）。
  final bool tokenSidecarWritten;

  int get cueCount => result.cues.length;
  int get totalBatches => result.totalBatches;
  int get appliedBatches => result.appliedBatches;
  int get skippedBatches => result.skippedBatches;
  int get changedCues => result.changedCues;
  SubtitleAiUsageTally get usage => result.usage;
}

String _rawSrtPath(String srtPath) =>
    p.join(p.dirname(srtPath), kAsrRawTranscriptFileName);

String _cueTokensPath(String srtPath) =>
    p.join(p.dirname(srtPath), AsrJobFiles.cueTokens);

String _rawCueTokensPath(String srtPath) =>
    p.join(p.dirname(srtPath), kAsrRawCueTokensFileName);

/// [srtPath] 同目录是否有校对前的原稿备份。
bool asrTranscriptHasProofreadBackup(String srtPath) =>
    File(_rawSrtPath(srtPath)).existsSync();

/// 把原稿备份拷回 [srtPath]（与同目录 sidecar，备份存在时）。没有备份返回 false。
/// 还原后保留备份文件。与其它写方互斥（[AsrTranscriptWriteLock]）。
Future<bool> restoreAsrTranscriptOriginal(String srtPath) =>
    AsrTranscriptWriteLock.run(srtPath, () async {
      await settleAsrTranscript(srtPath);
      final File rawSrt = File(_rawSrtPath(srtPath));
      if (!rawSrt.existsSync()) return false;
      final File rawTokens = File(_rawCueTokensPath(srtPath));
      await _commit(srtPath).commit(<FileSetChange>[
        FileSetChange(srtPath, await rawSrt.readAsBytes()),
        if (rawTokens.existsSync())
          FileSetChange(_cueTokensPath(srtPath), await rawTokens.readAsBytes()),
      ]);
      return true;
    });

/// 视频「语音转录」拷进 app 字幕目录的转录稿：`speech-<视频>-<时刻>.srt`。
const String kSpeechSubtitleFilePrefix = 'speech-';

/// 转录稿的拷贝只可能在 app 的字幕目录里、是这样的名字；写回只跟着换这些。
final FileSetCopies asrTranscriptCopies = FileSetCopies(
  directory: () async => enginePaths is UninstalledEnginePaths
      ? null
      : await enginePaths.videoSubtitlesDirectory(),
  name: RegExp('^$kSpeechSubtitleFilePrefix[A-Za-z0-9_-]+\\.srt\$'),
);

FileSetCommit _commit(String srtPath) => FileSetCommit(
  File(p.join(p.dirname(srtPath), kAsrTranscriptCommitFileName)),
  files: <String>[srtPath, _cueTokensPath(srtPath)],
  copies: asrTranscriptCopies,
);

/// 上次写这份稿断在中间的接着做完；读它、比对拷贝之前先调。
Future<void> settleAsrTranscript(String srtPath) => _commit(srtPath).settle();

/// 一份转录稿：cue 与它带不带逐 token 时间。
class AsrTranscriptContent {
  const AsrTranscriptContent({
    required this.cues,
    required this.hasTokenTiming,
  });

  final List<AsrCue> cues;

  /// 同目录 sidecar 合法、[cues] 里带着它的逐 token 时间。
  final bool hasTokenTiming;

  /// 换成改过字的 [next]：行数与每行起止时间必须不变、没有空行，否则抛
  /// [StateError]（`serializeAsrCuesToSrt` / `serializeAsrCueTokens` 跳过空文本 cue，
  /// 出现就会与 sidecar 错行）。
  AsrTranscriptContent withCues(List<AsrCue> next) {
    if (next.length != cues.length) {
      throw StateError(
        'ASR proofread changed cue count: ${cues.length} -> ${next.length}',
      );
    }
    for (int i = 0; i < next.length; i++) {
      if (next[i].startMs != cues[i].startMs ||
          next[i].endMs != cues[i].endMs) {
        throw StateError('ASR proofread changed timing of cue $i');
      }
      if (next[i].text.isEmpty) {
        throw StateError('ASR proofread produced an empty cue at $i');
      }
    }
    return AsrTranscriptContent(cues: next, hasTokenTiming: hasTokenTiming);
  }
}

/// 给 [srtPath]（与同目录 sidecar）留原稿备份；已有的不动，保住最初的原稿。
Future<void> backUpAsrTranscriptOriginal(String srtPath) async {
  final File rawSrt = File(_rawSrtPath(srtPath));
  if (!rawSrt.existsSync()) {
    await writeBytesAtomically(rawSrt, await File(srtPath).readAsBytes());
  }
  final File tokens = File(_cueTokensPath(srtPath));
  final File rawTokens = File(_rawCueTokensPath(srtPath));
  if (!rawTokens.existsSync() && tokens.existsSync()) {
    await writeBytesAtomically(rawTokens, await tokens.readAsBytes());
  }
}

/// 读 [srtPath] 与同目录 sidecar。[original] = 读原稿备份（没有备份的那份退回当前的）。
/// sidecar 解析失败或行数与 cue 数不等：当作没有 token 时间。
Future<AsrTranscriptContent> readAsrTranscript(
  String srtPath, {
  bool original = false,
}) async {
  await settleAsrTranscript(srtPath);
  File pick(String current, String raw) =>
      original && File(raw).existsSync() ? File(raw) : File(current);
  final List<AsrCue> parsed = parseAsrTranscriptSrt(
    await pick(srtPath, _rawSrtPath(srtPath)).readAsString(),
  );
  final File tokensSource = pick(
    _cueTokensPath(srtPath),
    _rawCueTokensPath(srtPath),
  );
  List<AsrCueTokenTiming>? timings;
  if (tokensSource.existsSync()) {
    try {
      timings = parseAsrCueTokenTimings(await tokensSource.readAsString());
    } on FormatException {
      timings = null;
    }
    if (timings != null && timings.length != parsed.length) timings = null;
  }
  return AsrTranscriptContent(
    hasTokenTiming: timings != null,
    cues: timings == null
        ? parsed
        : <AsrCue>[
            for (int i = 0; i < parsed.length; i++)
              AsrCue(
                startMs: parsed[i].startMs,
                endMs: parsed[i].endMs,
                text: parsed[i].text,
                audioFileIndex: parsed[i].audioFileIndex,
                tokens: timings[i].tokens,
                tokenOffsetsMs: timings[i].offsetsMs,
                tokenEndOffsetsMs: timings[i].endOffsetsMs,
              ),
          ],
  );
}

/// 把 [content] 写回 [srtPath]；带 token 时间时连同 sidecar 一起（没有的不写、也不删
/// 已有的）。[copyPath] 是与它逐字节相同的拷贝，一起换。几份一次提交，断在中间时下次打开
/// 接着做完；拷贝已经不是现在这份稿的样子时什么都不写、抛 [FileSetConflict]。
Future<void> writeAsrTranscript(
  String srtPath,
  AsrTranscriptContent content, {
  String? copyPath,
}) async {
  final List<int> srt = utf8.encode(serializeAsrCuesToSrt(content.cues));
  final List<int>? current = copyPath == null
      ? null
      : await File(srtPath).readAsBytes();
  await _commit(srtPath).commit(<FileSetChange>[
    FileSetChange(srtPath, srt),
    if (content.hasTokenTiming)
      FileSetChange.text(
        _cueTokensPath(srtPath),
        serializeAsrCueTokens(content.cues),
      ),
    if (copyPath != null)
      FileSetChange(
        copyPath,
        srt,
        expected: (Uint8List copy) =>
            const ListEquality<int>().equals(copy, current),
      ),
  ]);
}

/// 校对 [srtPath]（转录产物）并原子写回；同目录 sidecar 合法时一并重写。
///
/// - 原稿备份只在不存在时写；校对输入优先读备份（重跑总从原稿出发）。
/// - sidecar 解析失败或行数与 cue 数不等：当作没有 token 时间，且不写 sidecar
///   （也不删已有的）。
/// - 请求失败 / 取消原样抛出，[srtPath] 与 sidecar 不动；已经答完的批留在同目录的
///   [kAsrProofreadPartialFileName]，重跑只问剩下的。
/// - 从读稿到写回全程占着这份稿（[AsrTranscriptWriteLock]）：写下的是整份，中途让别的
///   写方写进来就会被盖掉。
Future<AsrTranscriptProofreadFileOutcome> proofreadAsrTranscriptFile({
  required String srtPath,
  required AsrTranscriptProofreader proofreader,
  SubtitleCancelToken cancel = const SubtitleNeverCancel(),
  void Function(int doneBatches, int totalBatches)? onProgress,
}) => AsrTranscriptWriteLock.run(
  srtPath,
  () => _proofreadFile(srtPath, proofreader, cancel, onProgress),
  proofreading: true,
);

Future<AsrTranscriptProofreadFileOutcome> _proofreadFile(
  String srtPath,
  AsrTranscriptProofreader proofreader,
  SubtitleCancelToken cancel,
  void Function(int doneBatches, int totalBatches)? onProgress,
) async {
  throwIfSubtitleCancelled(cancel);
  await settleAsrTranscript(srtPath);
  await backUpAsrTranscriptOriginal(srtPath);
  final AsrTranscriptContent original = await readAsrTranscript(
    srtPath,
    original: true,
  );
  final List<AsrCue> input = original.cues;

  final AsrProofreadPartialStore partial = AsrProofreadPartialStore(
    File(p.join(p.dirname(srtPath), kAsrProofreadPartialFileName)),
  );
  final AsrTranscriptProofreadOutcome result = await proofreader.proofread(
    input,
    partial: partial,
    cancel: cancel,
    onProgress: onProgress,
  );
  throwIfSubtitleCancelled(cancel);

  await writeAsrTranscript(srtPath, original.withCues(result.cues));
  await partial.clear();
  return AsrTranscriptProofreadFileOutcome(
    result: result,
    tokenSidecarWritten: original.hasTokenTiming,
  );
}

final RegExp _srtTimingLine = RegExp(
  r'^(\d{2,}):(\d{2}):(\d{2}),(\d{3}) --> (\d{2,}):(\d{2}):(\d{2}),(\d{3})$',
);

/// 严格解析 `serializeAsrCuesToSrt` 的产物（容忍 `\r\n` 与 BOM）。序号必须从 1
/// 连续递增、时间行必须是 `HH:MM:SS,mmm --> HH:MM:SS,mmm`、正文非空；多行正文以
/// 空格拼接。不合格抛 [FormatException]。audioFileIndex 一律为 0（SRT 不带）。
List<AsrCue> parseAsrTranscriptSrt(String source) {
  String text = source.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (text.startsWith('﻿')) text = text.substring(1);
  final List<String> lines = text.split('\n');
  final List<AsrCue> out = <AsrCue>[];
  int i = 0;
  int ms(RegExpMatch m, int g) =>
      int.parse(m.group(g)!) * 3600000 +
      int.parse(m.group(g + 1)!) * 60000 +
      int.parse(m.group(g + 2)!) * 1000 +
      int.parse(m.group(g + 3)!);
  while (true) {
    while (i < lines.length && lines[i].trim().isEmpty) {
      i++;
    }
    if (i >= lines.length) break;
    final int expected = out.length + 1;
    if (int.tryParse(lines[i].trim()) != expected) {
      throw FormatException('SRT: expected cue index $expected', source, i);
    }
    i++;
    final RegExpMatch? timing = i < lines.length
        ? _srtTimingLine.firstMatch(lines[i].trim())
        : null;
    if (timing == null) {
      throw FormatException('SRT: bad timing line for cue $expected');
    }
    i++;
    final List<String> body = <String>[];
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      body.add(lines[i].trim());
      i++;
    }
    final String cueText = body.join(' ');
    if (cueText.isEmpty) {
      throw FormatException('SRT: empty text for cue $expected');
    }
    out.add(
      AsrCue(
        startMs: ms(timing, 1),
        endMs: ms(timing, 5),
        text: cueText,
        audioFileIndex: 0,
      ),
    );
  }
  return out;
}
