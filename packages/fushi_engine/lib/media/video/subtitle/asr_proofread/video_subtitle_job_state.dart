/// 视频字幕管线任务目录的产物名与 `state.json`：管线本体与外部 AI 的写回
/// （`subtitle_transcript_edit.dart`）共用同一份归属记录。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/foundation/file_set_commit.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart';
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_origin.dart';
import 'package:path/path.dart' as p;

/// 各阶段产物的文件名。
abstract final class VideoSubtitleJobFiles {
  static String drafts(String recognizerId) => 'drafts.$recognizerId.json';
  static const String proofreadDir = 'proofread';
  static const String consistency = 'consistency.json';
  static const String finalCues = 'final.json';
  static const String state = 'state.json';

  /// 字幕稿、导出的字幕与 [state] 一次提交的日志（[FileSetCommit]），平时不存在。
  static const String commit = 'commit.json';

  /// 证据轨缓存（按来源身份 + 识别器作废）。
  static const String evidence = 'evidence.json';

  /// 上一次 AI 校对实际用的那份证据。与 [evidence] 分开存：后者每次运行按来源重收，关 AI
  /// 跑一遍也会换掉它，「只重跑写法统一」要认的却是付过费的校对当时那份。
  static const String proofreadEvidence = 'evidence.proofread.json';

  /// 歌词补齐的逐段结果。
  static const String lyrics = 'lyrics.json';

  /// 整个 [VideoSubtitlePipeline.jobsRoot] 共用的歌曲判定缓存（按任务 id）。
  static const String clipKinds = 'clip_kinds.json';
}

/// 管线写字幕时在 `state.json` 里记下的作者标记。
const String kVideoSubtitlePipelineWriter = 'fushi-video-subtitle-pipeline';

/// `state.json`：视频路径、识别器、时长，以及本管线写过哪些字幕（路径 → 内容 sha1，
/// 用来认「这个已存在的字幕是不是我写的」）。
class VideoSubtitleJobState {
  VideoSubtitleJobState._(this._dir, this.outputs);

  final Directory _dir;

  /// 这个任务可以写的字幕（`videoSubtitleOutputPaths`）；提交与续做只碰它们和任务目录里
  /// 自己的记录。
  final List<String> outputs;

  FileSetCommit get _commit => FileSetCommit(
    File(p.join(_dir.path, VideoSubtitleJobFiles.commit)),
    files: <String>[
      p.join(_dir.path, VideoSubtitleJobFiles.finalCues),
      p.join(_dir.path, VideoSubtitleJobFiles.state),
      ...outputs,
    ],
  );

  /// 读 [dir] 的记录。上次写字幕断在中间的先接着做完：字幕换了、记录还没跟上时，自己写的
  /// 字幕会被认成用户改过。
  static Future<VideoSubtitleJobState> open(
    Directory dir, {
    required List<String> outputs,
  }) async {
    await VideoSubtitleJobState._(dir, outputs)._commit.settle();
    return VideoSubtitleJobState._read(dir, outputs);
  }

  factory VideoSubtitleJobState._read(Directory dir, List<String> outputs) {
    final File f = File(p.join(dir.path, VideoSubtitleJobFiles.state));
    final VideoSubtitleJobState s = VideoSubtitleJobState._(dir, outputs);
    if (!f.existsSync()) return s;
    try {
      final Object? decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return s;
      s
        ..videoPath = decoded['videoPath'] as String?
        ..recognizerId = decoded['recognizer'] as String?
        ..durationMs = (decoded['durationMs'] as num?)?.round()
        ..evidenceFingerprint = decoded['evidence'] as String?
        ..audioStream = (decoded['audioStream'] as num?)?.round()
        ..frames = decoded['frames'] as bool?
        ..settingKey = decoded['settingKey'] as String? ?? ''
        ..otherSubtitles = decoded['otherSubtitles'] as bool?
        ..useGlossary = decoded['glossary'] as bool?;
      final Object? exports = decoded['exports'];
      if (exports is Map) {
        exports.forEach((Object? k, Object? v) {
          if (k is String && v is String) s.exports[k] = v;
        });
      }
    } on FormatException {
      return VideoSubtitleJobState._(dir, outputs);
    }
    return s;
  }

  String? videoPath;
  String? recognizerId;
  int? durationMs;

  /// 识别稿用的音轨（全局流序号）；null = 按识别语言挑的那条（改版前的任务同此）。
  int? audioStream;

  /// 上一次 S3 用的证据指纹（[subtitleEvidenceFingerprint]；空 = 无证据）。
  String? evidenceFingerprint;

  /// 上一次 S3 有没有带画面参考（null = 改版前的任务 / 没开过 AI，按没带认）。
  bool? frames;
  String settingKey = '';

  /// 上一次 S3 有没有对照其它语言字幕（null = 加开关之前的任务，那时恒用）。只供「只重跑
  /// 写法统一」逐集沿用；校对缓存作不作废由 [evidenceFingerprint] 判。
  bool? otherSubtitles;

  /// 上一次 S3 有没有用专名表（null = 加开关之前的任务，那时恒用）。
  bool? useGlossary;
  final Map<String, String> exports = <String, String>{};

  /// [path] 现在的内容是不是本管线上次写进去的那份（字幕归属的唯一判据：对不上 = 用户
  /// 改过或换成了别的文件，管线与外部 AI 的写回都不碰它）。
  bool wrote(String path) {
    final String? recorded = exports[path];
    final File f = File(path);
    if (recorded == null || !f.existsSync()) return false;
    return sha1.convert(f.readAsBytesSync()).toString() == recorded;
  }

  /// 写 [subtitles]（路径 → 内容）并记下它们的归属（内容哈希）；给了 [finalCues] 时
  /// `final.json` 一起换。几份文件一次提交，断在中间时下次 [open] 接着做完。
  ///
  /// [onlyOwned] = 每份字幕都必须仍是本管线上次写下的样子，否则一份都不写、抛
  /// [FileSetConflict]。
  Future<void> export(
    Map<String, String> subtitles, {
    String? finalCues,
    bool onlyOwned = false,
  }) async {
    final Map<String, String> before = Map<String, String>.of(exports);
    subtitles.forEach((String path, String content) {
      exports[path] = sha1.convert(utf8.encode(content)).toString();
    });
    // 先登记来源再换文件：断在中间最多多一条没有用上的登记，不会有一份认不出来源的字幕。
    for (final String content in subtitles.values) {
      await recordSpeechSubtitleText(content);
    }
    try {
      await _commit.commit(<FileSetChange>[
        if (finalCues != null)
          FileSetChange.text(
            p.join(_dir.path, VideoSubtitleJobFiles.finalCues),
            finalCues,
          ),
        for (final MapEntry<String, String> e in subtitles.entries)
          FileSetChange.text(
            e.key,
            e.value,
            expected: onlyOwned
                ? (Uint8List current) =>
                      sha1.convert(current).toString() == before[e.key]
                : null,
          ),
        FileSetChange.text(
          p.join(_dir.path, VideoSubtitleJobFiles.state),
          _encoded(),
        ),
      ]);
    } on Object {
      exports
        ..clear()
        ..addAll(before);
      rethrow;
    }
  }

  Future<void> save(Directory dir) => writeSubtitleJobFileAtomic(
    File(p.join(dir.path, VideoSubtitleJobFiles.state)),
    _encoded(),
  );

  String _encoded() =>
      const JsonEncoder.withIndent(' ').convert(<String, Object?>{
        'writer': kVideoSubtitlePipelineWriter,
        'videoPath': videoPath,
        'recognizer': recognizerId,
        'durationMs': durationMs,
        if (audioStream != null) 'audioStream': audioStream,
        if (evidenceFingerprint != null) 'evidence': evidenceFingerprint,
        if (frames != null) 'frames': frames,
        if (settingKey.isNotEmpty) 'settingKey': settingKey,
        if (otherSubtitles != null) 'otherSubtitles': otherSubtitles,
        if (useGlossary != null) 'glossary': useGlossary,
        'exports': exports,
      });
}
