/// 图形字幕（PGS / VobSub / DVB）整轨识别出来的文字稿：外部 AI 校对识别结果时读写的那一份。
///
/// 识别产物是字幕目录里的一个 SRT，旁边放一份记录（`<字幕>.ocr.json`）：逐条文字与时间、
/// SRT 的内容哈希、改过的行最初的文字。
///
/// **能写哪些文件**：有记录、且 SRT 现在的内容与记录的哈希一致才写。用户自带的字幕没有
/// 记录，用户改过的对不上哈希，两种都不碰；文件名像不像识别产物不作数。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fushi_engine/asr/transcript_line_edit.dart';
import 'package:fushi_engine/media/video/subtitle/asr_proofread/subtitle_draft.dart'
    show writeSubtitleJobFileAtomic;
import 'package:fushi_engine/media/video/subtitle/srt_writer.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:path/path.dart' as p;

/// 识别产物的文件名前缀（播放页整轨识别与整库补字幕共用）。
const String kImageSubtitleFilePrefix = 'graphic-ocr-';

class ImageSubtitleTranscript {
  ImageSubtitleTranscript._({
    required this.subtitlePath,
    required this.bookUid,
    required this.videoPath,
    required this.streamIndex,
    required this.cues,
    required this.originals,
    required String sha1,
  }) : _sha1 = sha1;

  final String subtitlePath;

  /// 识别时正在放的条目；清它缓存的字幕句要用。
  final String? bookUid;

  /// 图形轨所在的本机视频文件与流序号：外部 AI 想看原图时从这里取。远端视频为 null。
  final String? videoPath;
  final int? streamIndex;

  /// 行号就是下标。
  final List<SrtBlock> cues;

  /// 改过的行号 → 识别出来的原文。
  final Map<int, String> originals;
  String _sha1;

  static String _recordPath(String subtitlePath) => '$subtitlePath.ocr.json';

  /// 对外的稿 id：字幕文件名去掉扩展名。
  String get id => p.basenameWithoutExtension(subtitlePath);

  /// [id] 是不是识别产物的 id（同时挡住路径分隔符与 `..`）。
  static bool isId(String id) => RegExp(
    '^$kImageSubtitleFilePrefix[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)*\$',
  ).hasMatch(id);

  /// 写下识别结果（SRT 与记录）。[cues] 不能为空，也不能有空文字的条目。
  static Future<ImageSubtitleTranscript> create({
    required String subtitlePath,
    required List<SrtBlock> cues,
    required String? bookUid,
    String? videoPath,
    int? streamIndex,
  }) async {
    final ImageSubtitleTranscript transcript = ImageSubtitleTranscript._(
      subtitlePath: subtitlePath,
      bookUid: bookUid,
      videoPath: videoPath,
      streamIndex: streamIndex,
      cues: List<SrtBlock>.of(cues),
      originals: <int, String>{},
      sha1: '',
    );
    await Directory(p.dirname(subtitlePath)).create(recursive: true);
    await transcript._save();
    return transcript;
  }

  /// [subtitlePath] 的识别稿；不是识别产物、字幕不在了或记录坏了返回 null。
  static Future<ImageSubtitleTranscript?> open(String subtitlePath) async {
    final File record = File(_recordPath(subtitlePath));
    if (!await record.exists() || !await File(subtitlePath).exists()) {
      return null;
    }
    try {
      final Object? json = jsonDecode(await record.readAsString());
      if (json is! Map) return null;
      final Object? rows = json['cues'];
      final Object? hash = json['sha1'];
      if (rows is! List || hash is! String) return null;
      final Object? originals = json['originals'];
      return ImageSubtitleTranscript._(
        subtitlePath: subtitlePath,
        bookUid: json['bookUid'] as String?,
        videoPath: json['videoPath'] as String?,
        streamIndex: (json['streamIndex'] as num?)?.toInt(),
        cues: <SrtBlock>[
          for (final Object? row in rows)
            if (row case <Object?>[
              final int start,
              final int end,
              final String text,
            ])
              (startMs: start, endMs: end, text: text)
            else
              throw const FormatException('bad cue'),
        ],
        originals: <int, String>{
          if (originals is Map)
            for (final MapEntry<Object?, Object?> e in originals.entries)
              int.parse('${e.key}'): '${e.value}',
        },
        sha1: hash,
      );
    } on FormatException {
      return null;
    }
  }

  static Future<ImageSubtitleTranscript?> openById(
    Directory subtitlesDirectory,
    String id,
  ) async => isId(id) ? open(p.join(subtitlesDirectory.path, '$id.srt')) : null;

  String get revision => transcriptTimelineRevision(<(int, int)>[
    for (final SrtBlock c in cues) (c.startMs, c.endMs),
  ]);

  /// 字幕文件仍是 Fushi 上次写下的样子。
  Future<bool> isOwned() async {
    final File file = File(subtitlePath);
    return await file.exists() &&
        sha1.convert(await file.readAsBytes()).toString() == _sha1;
  }

  /// 判定外部 AI 的提交。与校对生成的字幕同一套短码；不同的是保留换行（图形字幕一屏常有
  /// 两行，换行是原样识别出来的），也不改标点。
  TranscriptEditPlan plan(
    List<TranscriptLineEdit> edits, {
    SettingMap settings = SettingMap.empty,
  }) {
    final List<TranscriptLineChange> changes = <TranscriptLineChange>[];
    final List<TranscriptLineRejection> rejected = <TranscriptLineRejection>[];
    final Set<int> seen = <int>{};
    int unchanged = 0;
    for (final TranscriptLineEdit e in edits) {
      if (e.id < 0 || e.id >= cues.length) {
        rejected.add(TranscriptLineRejection(e.id, 'unknown_id'));
        continue;
      }
      if (!seen.add(e.id)) {
        rejected.add(TranscriptLineRejection(e.id, 'duplicate_id'));
        continue;
      }
      final String text = _normalized(e.text);
      if (text.isEmpty) {
        rejected.add(TranscriptLineRejection(e.id, 'empty_text'));
        continue;
      }
      final String current = cues[e.id].text;
      if (!settings.keepsMarkers(settings.mask(current), text)) {
        rejected.add(TranscriptLineRejection(e.id, 'setting_marker_mismatch'));
        continue;
      }
      final String after = settings.isEmpty ? text : settings.restore(text);
      if (after == current) {
        unchanged++;
      } else {
        changes.add(
          TranscriptLineChange(id: e.id, before: current, after: after),
        );
      }
    }
    return TranscriptEditPlan(
      changes: changes,
      rejected: rejected,
      unchanged: unchanged,
    );
  }

  /// SRT 用空行分隔条目，文字里不能有空行。
  static String _normalized(String text) => LineSplitter.split(text)
      .map((String line) => line.trim())
      .where((String line) => line.isNotEmpty)
      .join('\n');

  /// 换掉这些行（行号 → 文字）。字幕被改过时什么都不写、返回 false。
  Future<bool> write(Map<int, String> texts) async {
    if (!await isOwned()) return false;
    texts.forEach((int id, String text) {
      final String original = originals.putIfAbsent(id, () => cues[id].text);
      if (original == text) originals.remove(id);
      cues[id] = (startMs: cues[id].startMs, endMs: cues[id].endMs, text: text);
    });
    await _save();
    return true;
  }

  /// 撤销一次写回：每一行现在仍是那次写下的字才放回，否则返回 false、什么都不写。
  Future<bool> restore(
    List<TranscriptLineChange> changes, {
    required String revision,
  }) async {
    if (this.revision != revision ||
        changes.any(
          (TranscriptLineChange c) =>
              c.id < 0 || c.id >= cues.length || cues[c.id].text != c.after,
        )) {
      return false;
    }
    return write(<int, String>{
      for (final TranscriptLineChange c in changes) c.id: c.before,
    });
  }

  Future<void> _save() async {
    final String srt = writeSrtBlocks(cues);
    _sha1 = sha1.convert(utf8.encode(srt)).toString();
    await writeSubtitleJobFileAtomic(File(subtitlePath), srt);
    await writeSubtitleJobFileAtomic(
      File(_recordPath(subtitlePath)),
      jsonEncode(<String, Object?>{
        'sha1': _sha1,
        if (bookUid != null) 'bookUid': bookUid,
        if (videoPath != null) 'videoPath': videoPath,
        if (streamIndex != null) 'streamIndex': streamIndex,
        if (originals.isNotEmpty)
          'originals': <String, String>{
            for (final MapEntry<int, String> e in originals.entries)
              '${e.key}': e.value,
          },
        'cues': <Object?>[
          for (final SrtBlock c in cues) <Object?>[c.startMs, c.endMs, c.text],
        ],
      }),
    );
  }
}
