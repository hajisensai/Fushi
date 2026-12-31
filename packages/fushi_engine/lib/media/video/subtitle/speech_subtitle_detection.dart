/// 播放器里一份字幕文件是不是 Fushi 语音识别出来的：登记（`speech_subtitle_origin.dart`）
/// 加上登记之前那些老字幕的认法。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/asr/asr_transcript_proofreader.dart'
    show kSpeechSubtitleFilePrefix;
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/video_subtitle_pipeline.dart'
    show isVideoSubtitlePipelineOutput;
import 'package:fushi_engine/media/video/subtitle/speech_subtitle_origin.dart';
import 'package:path/path.dart' as p;

/// 在线流 / 网页视频生成的字幕所在的子目录（`<字幕目录>/generated`）。
const String kGeneratedSubtitlesDirName = 'generated';

/// 互联主机代跑识别后取回来的字幕：`host-<12 位十六进制>-<原名>`。
final RegExp _hostGeneratedName = RegExp(r'^host-[0-9a-f]{12}-');

/// 只有识别管线会写的退路名：`<视频名>.<语言>.asr.srt` / `.asr.ass`。
final RegExp _asrFallbackName = RegExp(
  r'\.asr\.(srt|ass)$',
  caseSensitive: false,
);

/// 识别出来的字幕是纯文本，几小时的片子也只有几百 KB。比这还大的（图形字幕 `.sup` 常有
/// 上百 MB）不会是，不必读一遍。
const int kMaxSpeechSubtitleBytes = 32 * 1024 * 1024;

/// [path] 这份字幕是不是识别出来的。
///
/// 先查登记；没有登记的按产物命名认（登记之前生成的只剩这条线索），再不行就问管线自己：
/// [mediaPath]（字幕配的那个视频）和 [jobsRoot] 都给了时，`state.json` 里记着它写过哪些
/// 字幕。认出来的补一条登记，之后清掉识别缓存或把字幕搬走也还认得。
///
/// 文件读不了（已删 / 网络盘断开）时抛 [FileSystemException]，由调用方决定怎么办。
Future<bool> isSpeechSubtitleFile(
  String path, {
  String? mediaPath,
  Directory? jobsRoot,
}) async {
  if (await File(path).length() > kMaxSpeechSubtitleBytes) return false;
  if (await isRecordedSpeechSubtitleFile(path)) return true;
  final bool generated =
      await _hasGeneratedName(path) ||
      (mediaPath != null &&
          jobsRoot != null &&
          await isVideoSubtitlePipelineOutput(
            jobsRoot: jobsRoot,
            mediaPath: mediaPath,
            path: path,
          ));
  if (generated) await recordSpeechSubtitleFile(path);
  return generated;
}

/// 把 [derivedText]（从 [sourcePath] 那份字幕改出来的一份 SRT）登记成同一来源。[sourcePath]
/// 为 null 或已经读不到时没有来源可继承。
Future<void> inheritSpeechSubtitleFileOrigin({
  required String? sourcePath,
  required String derivedText,
  String? mediaPath,
  Directory? jobsRoot,
}) async {
  if (sourcePath == null || !await File(sourcePath).exists()) return;
  if (await isSpeechSubtitleFile(
    sourcePath,
    mediaPath: mediaPath,
    jobsRoot: jobsRoot,
  )) {
    await recordSpeechSubtitleBytes(utf8.encode(derivedText));
  }
}

Future<bool> _hasGeneratedName(String path) async {
  final String name = p.basename(path);
  if (_asrFallbackName.hasMatch(name)) return true;
  if (enginePaths is UninstalledEnginePaths) return false;
  // 下面两种名字只在 app 自己的字幕目录里才有这个意思。
  final String root = (await enginePaths.videoSubtitlesDirectory()).path;
  final String parent = p.dirname(path);
  if (p.equals(parent, p.join(root, kGeneratedSubtitlesDirName))) return true;
  return p.equals(parent, root) &&
      (name.startsWith(kSpeechSubtitleFilePrefix) ||
          _hostGeneratedName.hasMatch(name));
}
