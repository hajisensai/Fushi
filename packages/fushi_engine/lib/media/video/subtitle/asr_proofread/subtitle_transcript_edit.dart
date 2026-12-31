/// 视频字幕稿（管线的 `final.json` 与它导出的字幕文件）的外部 AI 读写。
///
/// 判定走三种稿共用的 [planTranscriptEdits]（逐行核对读取之后变没变），改写的收取与内置 AI
/// 校对（S3 / S4）同一套：占位标记写坏就弃用、标点统一成全角（[acceptedSubtitleText]）。与 S3
/// 不同的是**不许把一行清空**：S3 用空文字表示删行，而写回承诺行数与时间轴不变。
///
/// `final.json`、导出的字幕与归属记录 `state.json` 一次提交（[FileSetCommit]），断在中间时
/// 下次打开接着做完。
///
/// **能写哪些文件**：任务目录 `state.json` 记着本管线写过的每个字幕及其内容哈希，文件现在
/// 的内容与记录一致（[VideoSubtitleJobState.wrote]）才写。用户自带的字幕没有记录，用户改过
/// 的对不上哈希，两种都不碰。文件名像不像产物不作数。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/asr/transcript_line_edit.dart';
import 'package:fushi_engine/foundation/file_set_commit.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_ass_style_reference_loader.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_ass_style_transfer.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_evidence.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_language.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_proofreader.dart'
    show acceptedSubtitleText;
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_job_state.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_render.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:path/path.dart' as p;

/// 字幕稿写不了的原因。
enum VideoSubtitleTranscriptProblem {
  /// 导出的字幕文件已经不在了。
  missing,

  /// 导出的字幕文件被改过 / 换成了别的文件：现在是用户的，不覆盖。
  changedOutside,

  /// 导出过带样式的 ASS，现在取不到参考样式：只改 SRT 会让两份字幕内容不一致。
  styleReferenceUnavailable,
}

class VideoSubtitleTranscriptRefused implements Exception {
  const VideoSubtitleTranscriptRefused(this.problem);

  final VideoSubtitleTranscriptProblem problem;

  @override
  String toString() => 'VideoSubtitleTranscriptRefused(${problem.name})';
}

/// 一集字幕稿。行号 = `final.json` 里的下标。
class VideoSubtitleTranscript {
  VideoSubtitleTranscript._({
    required this.jobDir,
    required this.language,
    required this.state,
    required this.cues,
    required this.originals,
    required Map<String, Object?> json,
  }) : _json = json;

  /// 改过的行最初的文字在 `final.json` 里的键。管线重做这份稿时整个文件重写，记录随之
  /// 作废；只是重新导出则保留。
  static const String _originalsKey = 'originals';

  final Directory jobDir;
  final VideoSubtitleLanguage language;
  final VideoSubtitleJobState state;
  final List<SubtitleDraftCue> cues;

  /// 写回过的行号 → 第一次写回之前的文字（原稿备份）。
  final Map<int, String> originals;
  final Map<String, Object?> _json;

  /// 打开任务目录 [jobDir] 的字幕稿；没生成过、没导出过字幕（纯歌曲、没有台词）或记录坏了
  /// 返回 null。[outputs] = 这一集的字幕可以写在哪几个路径（`videoSubtitleOutputPaths`）；
  /// 记录里别的路径一律不认。
  static Future<VideoSubtitleTranscript?> open(
    Directory jobDir,
    VideoSubtitleLanguage language, {
    required List<String> outputs,
  }) async {
    // 先做完上次断在中间的写回，再读任何一份。
    final VideoSubtitleJobState state = await VideoSubtitleJobState.open(
      jobDir,
      outputs: outputs,
    );
    final File file = File(
      p.join(jobDir.path, VideoSubtitleJobFiles.finalCues),
    );
    if (!await file.exists()) return null;
    try {
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map || decoded['cues'] is! List) return null;
      final Map<String, Object?> json = decoded.cast<String, Object?>();
      final VideoSubtitleTranscript transcript = VideoSubtitleTranscript._(
        jobDir: jobDir,
        language: language,
        state: state,
        cues: <SubtitleDraftCue>[
          for (final Object? c in json['cues']! as List<Object?>)
            if (c is Map) SubtitleDraftCue.fromJson(c.cast<String, Object?>()),
        ],
        originals: <int, String>{
          if (json[_originalsKey] case final Map<Object?, Object?> saved)
            for (final MapEntry<Object?, Object?> e in saved.entries)
              if ((int.tryParse('${e.key}'), e.value) case (
                final int id,
                final String text,
              ))
                id: text,
        },
        json: json,
      );
      return transcript._exported('.srt').isEmpty ? null : transcript;
    } on FormatException {
      return null;
    }
  }

  String get revision => transcriptTimelineRevision(<(int, int)>[
    for (final SubtitleDraftCue c in cues) (c.startMs, c.endMs),
  ]);

  List<String> _exported(String extension) => <String>[
    for (final String path in state.exports.keys)
      if (p.extension(path).toLowerCase() == extension &&
          state.outputs.any((String output) => p.equals(output, path)))
        path,
  ];

  List<String> _owned(String extension) => <String>[
    for (final String path in _exported(extension))
      if (state.wrote(path)) path,
  ];

  /// 现在写不了的原因；null = 可以写。
  VideoSubtitleTranscriptProblem? get problem => _owned('.srt').isNotEmpty
      ? null
      : _exported('.srt').any((String path) => File(path).existsSync())
      ? VideoSubtitleTranscriptProblem.changedOutside
      : VideoSubtitleTranscriptProblem.missing;

  /// 这份稿对应的 SRT（写不了时是最近记录的那个路径）。
  String get subtitlePath {
    final List<String> targets = _targetSrts();
    return targets.isNotEmpty ? targets.first : _exported('.srt').last;
  }

  /// 要写的 SRT：归属对得上、且内容就是这份稿渲染出来的。以前导出到 `.asr.srt` 退路、
  /// 后来又写回正名的，旧退路内容对不上，不动。渲染规则随版本变过时退回全部归属对得上的。
  List<String> _targetSrts() {
    final List<String> owned = _owned('.srt');
    final String rendered = renderVideoSubtitleSrt(
      videoSubtitleExportOrder(cues),
    );
    final List<String> current = <String>[
      for (final String path in owned)
        if (File(path).readAsStringSync() == rendered) path,
    ];
    return current.isEmpty ? owned : current;
  }

  /// 与内置校对用的同一份证据：这份稿经过 AI 校对的取校对当时那份，否则取生成时收的。
  Future<SubtitleEvidenceIndex> loadEvidence() async {
    for (final String name in <String>[
      if (_json['proofread'] == true) VideoSubtitleJobFiles.proofreadEvidence,
      VideoSubtitleJobFiles.evidence,
    ]) {
      final File file = File(p.join(jobDir.path, name));
      if (!await file.exists()) continue;
      try {
        final Object? decoded = jsonDecode(await file.readAsString());
        if (decoded is Map) {
          return SubtitleEvidenceIndex(
            decodeSubtitleEvidenceTracks(decoded['tracks']),
            targetLanguage: language.tag,
          );
        }
      } on FormatException {
        continue;
      }
    }
    return SubtitleEvidenceIndex(
      const <SubtitleEvidenceTrack>[],
      targetLanguage: language.tag,
    );
  }

  /// 一行的文字是 [text] 时给外部 AI 的指纹（[transcriptLineRev]）。
  static String lineRev(
    String text,
    SettingMap settings,
    PrivateFingerprint fingerprint,
  ) => transcriptLineRev(
    text,
    settings: settings,
    fingerprint: fingerprint,
    normalize: normalizedTranscriptLine,
  );

  /// 判定外部 AI 的提交。
  TranscriptEditPlan plan(
    List<TranscriptLineEdit> edits, {
    required PrivateFingerprint fingerprint,
    SettingMap settings = SettingMap.empty,
  }) => planTranscriptEdits(
    <String>[for (final SubtitleDraftCue c in cues) c.text],
    edits,
    settings: settings,
    fingerprint: fingerprint,
    normalize: normalizedTranscriptLine,
    accept: (String masked, String text) =>
        acceptedSubtitleText(masked, text, settings),
  );

  /// 把 [texts]（行号 → 文字）写进 `final.json` 与导出的字幕（SRT，以及本管线写的带样式
  /// ASS），返回写了的字幕路径。归属对不上 / 样式参考取不到时抛
  /// [VideoSubtitleTranscriptRefused]，什么都没写。
  Future<List<String>> write(
    Map<int, String> texts, {
    required SubtitleStyleReferenceLoader loadStyleReference,
  }) async {
    final VideoSubtitleTranscriptProblem? refused = problem;
    if (refused != null) throw VideoSubtitleTranscriptRefused(refused);
    final List<String> srts = _targetSrts();
    final List<String> styled = _owned('.ass');
    final AssStyleReference? reference = styled.isEmpty
        ? null
        : await _loadReference(loadStyleReference);
    if (styled.isNotEmpty && reference == null) {
      throw const VideoSubtitleTranscriptRefused(
        VideoSubtitleTranscriptProblem.styleReferenceUnavailable,
      );
    }
    texts.forEach((int id, String text) {
      final String original = originals.putIfAbsent(id, () => cues[id].text);
      if (original == text) originals.remove(id);
      cues[id] = cues[id].copyWith(text: text);
    });
    _json['cues'] = <Map<String, Object?>>[
      for (final SubtitleDraftCue c in cues) c.toJson(),
    ];
    if (originals.isEmpty) {
      _json.remove(_originalsKey);
    } else {
      _json[_originalsKey] = <String, String>{
        for (final MapEntry<int, String> e in originals.entries)
          '${e.key}': e.value,
      };
    }
    final List<SubtitleDraftCue> ordered = videoSubtitleExportOrder(cues);
    final String srt = renderVideoSubtitleSrt(ordered);
    final String? ass = reference == null
        ? null
        : renderVideoSubtitleStyledAss(ordered, reference);
    try {
      await state.export(
        <String, String>{
          for (final String path in srts) path: srt,
          if (ass != null)
            for (final String path in styled) path: ass,
        },
        finalCues: const JsonEncoder.withIndent(' ').convert(_json),
        onlyOwned: true,
      );
    } on FileSetConflict {
      // 核对归属之后、换文件之前被别的程序改掉：一份都没写。
      throw const VideoSubtitleTranscriptRefused(
        VideoSubtitleTranscriptProblem.changedOutside,
      );
    }
    return <String>[...srts, ...styled];
  }

  /// 撤销一次写回：[changes] 每一行现在仍是那次写下的字才放回。返回写了的字幕路径；
  /// 对不上返回 null、什么都不写。
  Future<List<String>?> restore(
    List<TranscriptLineChange> changes, {
    required String revision,
    required SubtitleStyleReferenceLoader loadStyleReference,
  }) async {
    if (this.revision != revision ||
        problem != null ||
        changes.any(
          (TranscriptLineChange c) =>
              c.id < 0 || c.id >= cues.length || cues[c.id].text != c.after,
        )) {
      return null;
    }
    return write(<int, String>{
      for (final TranscriptLineChange c in changes) c.id: c.before,
    }, loadStyleReference: loadStyleReference);
  }

  Future<AssStyleReference?> _loadReference(
    SubtitleStyleReferenceLoader load,
  ) async {
    final String? video = state.videoPath;
    if (video == null) return null;
    try {
      return await load(
        video,
        // `.asr` 退路名只有管线会写（与管线认自己产物的口径相同）。
        isOwnOutput: (String path) =>
            state.wrote(path) ||
            RegExp(
              '\\.${RegExp.escape(language.tag)}\\.asr\\.(srt|ass)\$',
              caseSensitive: false,
            ).hasMatch(p.basename(path)),
      );
    } on IOException {
      return null;
    }
  }
}
